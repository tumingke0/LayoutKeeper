// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import ApplicationServices
import MacAdapters
import LayoutCore

/// Hidden diagnostic: `LayoutKeeper --dump-mission-control <out.txt>`. Read only (opens/closes Mission Control, never adds or removes Spaces).
enum MissionControlProbe {
    static func run(out: URL) {
        var log=[String](); let t0=Date()
        func L(_ s: String) { log.append(String(format:"%7.3f ",Date().timeIntervalSince(t0))+s) }
        func a(_ e: AXUIElement,_ k: String) -> AnyObject? { var v: AnyObject?; return AXUIElementCopyAttributeValue(e,k as CFString,&v) == .success ? v : nil }
        func desc(_ e: AXUIElement) -> String {
            var pid: pid_t=0; AXUIElementGetPid(e,&pid)
            return "\(a(e,"AXRole") as? String ?? "?")/\(a(e,"AXSubrole") as? String ?? "") id=\(a(e,"AXIdentifier") as? String ?? "") title=\(a(e,"AXTitle") as? String ?? "") pid=\(pid)"
        }
        L("trusted=\(AXIsProcessTrusted()) os=\(ProcessInfo.processInfo.operatingSystemVersionString)")
        guard let dockApp=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").first else { L("no dock"); return write(log,out) }
        let dock=AXUIElementCreateApplication(dockApp.processIdentifier)
        func mc() -> AXUIElement? { (a(dock,"AXChildren") as? [AXUIElement] ?? []).first { (a($0,"AXIdentifier") as? String)=="mc" } }
        func state(_ tag: String) {
            guard let m=mc() else { L("\(tag): no mc"); return }
            let c=(a(m,"AXChildren") as? [AXUIElement])?.count ?? -1,n=(a(m,"AXChildrenInNavigationOrder") as? [AXUIElement])?.count ?? -1,v=(a(m,"AXVisibleChildren") as? [AXUIElement])?.count ?? -1
            let wins=(CGWindowListCopyWindowInfo([.optionOnScreenOnly],kCGNullWindowID) as? [[String:Any]] ?? []).filter { ($0[kCGWindowOwnerPID as String] as? Int32)==dockApp.processIdentifier }
            let layers=wins.map{ "\($0[kCGWindowLayer as String] ?? "?"):\($0[kCGWindowName as String] ?? "")" }
            L("\(tag): mc children=\(c) nav=\(n) visible=\(v) dockOnscreenWindows=\(wins.count) \(layers)")
        }
        func poll(_ tag: String,_ secs: Double) -> Bool {
            let end=Date().addingTimeInterval(secs)
            while Date()<end {
                RunLoop.current.run(until:Date().addingTimeInterval(0.25))
                state(tag)
                if let m=mc(),((a(m,"AXChildren") as? [AXUIElement])?.count ?? 0)>0 { return true }
            }
            return false
        }
        func hitTest(_ tag: String) {
            let sys=AXUIElementCreateSystemWide()
            let top=NSScreen.screens.first?.frame.maxY ?? 0
            for s in NSScreen.screens {
                for (fx,fy) in [(0.5,0.08),(0.5,0.5),(0.25,0.5)] {
                    let p=CGPoint(x:s.frame.minX+s.frame.width*fx,y:top-s.frame.maxY+s.frame.height*fy)
                    var el: AXUIElement?
                    let r=AXUIElementCopyElementAtPosition(sys,Float(p.x),Float(p.y),&el)
                    var chain=[String](); var cur=el
                    while let c=cur,chain.count<8 { chain.append(desc(c)); cur=a(c,"AXParent").map{ $0 as! AXUIElement } }
                    L("\(tag) hit \(Int(p.x)),\(Int(p.y)) r=\(r.rawValue) \(chain.joined(separator:" <- "))")
                }
            }
        }
        state("initial")
        L("step1 NSWorkspace.openApplication Mission Control.app")
        let cfg=NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at:URL(fileURLWithPath:"/System/Applications/Mission Control.app"),configuration:cfg) { app,err in L("  open callback app=\(app?.bundleIdentifier ?? "nil") err=\(err.map{"\($0)"} ?? "nil")") }
        var ok=poll("after-open",2.5)
        hitTest("after-open")
        if !ok {
            for k in ["AXEnhancedUserInterface","AXManualAccessibility"] { L("set \(k) on dock -> \(AXUIElementSetAttributeValue(dock,k as CFString,kCFBooleanTrue).rawValue)") }
            ok=poll("after-enhanced",1.5)
        }
        if !ok {
            let esc=CGEventSource(stateID:.hidSystemState)
            for down in [true,false] { CGEvent(keyboardEventSource:esc,virtualKey:53,keyDown:down)?.post(tap:.cghidEventTap) }
            RunLoop.current.run(until:Date().addingTimeInterval(1))
            L("step2 post ctrl+up")
            for down in [true,false] { let e=CGEvent(keyboardEventSource:esc,virtualKey:126,keyDown:down); e?.flags = .maskControl; e?.post(tap:.cghidEventTap) }
            ok=poll("after-ctrlup",2.5)
            hitTest("after-ctrlup")
        }
        if ok, let m=mc() {
            var lines=[String]()
            func walk(_ e: AXUIElement,_ d: Int) { lines.append(String(repeating:"  ",count:d)+desc(e)+" actions=\({ var x: CFArray?; AXUIElementCopyActionNames(e,&x); return (x as? [String] ?? []).joined(separator:",") }())"); if d<10 { for c in a(e,"AXChildren") as? [AXUIElement] ?? [] { walk(c,d+1) } } }
            walk(m,0); L("TREE\n"+lines.joined(separator:"\n"))
        }
        let esc=CGEventSource(stateID:.hidSystemState)
        for down in [true,false] { CGEvent(keyboardEventSource:esc,virtualKey:53,keyDown:down)?.post(tap:.cghidEventTap) }
        RunLoop.current.run(until:Date().addingTimeInterval(1)); state("after-esc")
        L("driver.inspect():\n"+MissionControlDriver().inspect())
        write(log,out)
    }
    static func write(_ log: [String],_ out: URL) { try? log.joined(separator:"\n").write(to:out,atomically:true,encoding:.utf8) }
}

/// Hidden, user-approved test: `LayoutKeeper --test-add-remove-space <log.txt>`. Adds ONE Space on the external display
/// through the normal AutoSpacesRunner path, then removes that same new Space (one retry). Nothing else is touched.
enum AddRemoveSpaceTest {
    static func run(out: URL) {
        var log=[String](); let t0=Date()
        func L(_ s: String) { log.append(String(format:"%7.3f ",Date().timeIntervalSince(t0))+s); try? log.joined(separator:"\n").write(to:out,atomically:true,encoding:.utf8) }
        let spaces=ReadOnlySpaces(); let runner=AutoSpacesRunner(spaces:spaces)
        func census() -> (ext: [UInt64],bi: [UInt64],all: [Space])? {
            let d=MacEnvironment.displays()
            guard let all=try? spaces.spaces(displays:d) else { return nil }
            let e=Set(d.filter{ $0.role == .external }.map(\.token)),b=Set(d.filter{ $0.role == .builtIn }.map(\.token))
            return (all.filter{ e.contains($0.displayToken) && $0.kind == .ordinary }.map(\.id),all.filter{ b.contains($0.displayToken) && $0.kind == .ordinary }.map(\.id),all)
        }
        let ext=MacEnvironment.displays().filter{ $0.role == .external }
        L("trusted=\(AXIsProcessTrusted()) externals=\(ext.count)")
        guard ext.count==1,let before=census() else { L("ABORT: need exactly one external display and readable Spaces"); return }
        L("before: external=\(before.ext.count) \(before.ext) builtIn=\(before.bi.count) \(before.bi)")
        guard !AutoSpaces.fullScreenActive(before.all) else { L("ABORT: full-screen Space active"); return }
        let token=ext[0].token
        var done=false
        func finish() { done=true }
        runner.add(count:1,token:token) { r in
            L("add result: \(r)")
            guard case .success=r,let mid=census() else { finish(); return }
            L("after add: external=\(mid.ext.count) \(mid.ext) builtIn=\(mid.bi.count)")
            guard AutoSpaces.verifyAdded(before:before.ext,after:mid.ext),let new=mid.ext.first(where:{ !before.ext.contains($0) }) else { L("cannot identify new Space; NOT removing anything"); finish(); return }
            L("new Space id=\(new); removing it")
            func attempt(_ n: Int) {
                runner.remove(ids:[new],token:token) { r2 in
                    L("remove attempt \(n): \(r2)")
                    if case .failure=r2,n<2 { Thread.sleep(forTimeInterval:1); attempt(n+1); return }
                    if let end=census() {
                        L("final: external=\(end.ext.count) \(end.ext) builtIn=\(end.bi.count) \(end.bi)")
                        L(end.ext==before.ext && end.bi==before.bi ? "PASS: counts and ids identical to before" : "MISMATCH vs before")
                    }
                    finish()
                }
            }
            attempt(1)
        }
        let deadline=Date().addingTimeInterval(90)
        while !done && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.1)) }
        if !done { L("TIMEOUT") }
    }
}

/// Developer-only (LAYOUTKEEPER_DEV_SPACE_TEST=1 --test-leftover-cleanup <out> [--ask]): the leftover-desktop flow without
/// unplugging. Adds one desktop at the end of the built-in display, records it as a batch of a made-up monitor in a temporary
/// store next to <out>, then runs the real check and delete (with the switch back). Without --ask the delete is confirmed
/// automatically; with --ask the real notification is posted and the user clicks 删除 (needs no other LayoutKeeper running).
/// --switch-test (without --ask) afterwards switches the built-in display to another desktop and back through Mission Control.
/// Only the desktop it added can be deleted: if the plan refuses, it is removed with the plain remover and the reason logged.
enum LeftoverCleanupTest {
    static func run(out: URL,ask: Bool,switchTest: Bool=false) {
        var log=[String](); let t0=Date()
        func L(_ s: String) { log.append(String(format:"%7.3f ",Date().timeIntervalSince(t0))+s); try? log.joined(separator:"\n").write(to:out,atomically:true,encoding:.utf8) }
        let spaces=ReadOnlySpaces(); let runner=AutoSpacesRunner(spaces:spaces)
        let tokens=LeftoverSpacesController.displayTokens()
        L("trusted=\(AXIsProcessTrusted()) builtIn=\(tokens.builtIn != nil) external=\(tokens.external.map{ RestoreLog.d($0) } ?? "-") ask=\(ask)")
        guard AXIsProcessTrusted(),let builtIn=tokens.builtIn,tokens.external != nil else { L("ABORT: needs Accessibility, the built-in display and exactly one external display"); return }
        if ask,NSRunningApplication.runningApplications(withBundleIdentifier:Bundle.main.bundleIdentifier ?? "").count>1 { L("ABORT: --ask needs every other LayoutKeeper to be quit (notification clicks would go to it)"); return }
        func read() -> (bi: [Space],ext: [Space],all: [Space])? {
            guard let all=try? spaces.spaces(displays:MacEnvironment.displays()) else { return nil }
            return (all.filter{ $0.displayToken==builtIn && $0.kind == .ordinary },all.filter{ $0.displayToken != builtIn && $0.kind == .ordinary },all)
        }
        guard let before=read() else { L("ABORT: Spaces unreadable"); return }
        func desc(_ list: [Space]) -> String { list.map{ "\($0.id)\($0.active ? "*" : "")" }.joined(separator:",") }
        L("before: builtIn=[\(desc(before.bi))] external=[\(desc(before.ext))]")
        guard !AutoSpaces.fullScreenActive(before.all) else { L("ABORT: full-screen Space active"); return }
        let storeURL=out.deletingPathExtension().appendingPathExtension("store.json")
        try? FileManager.default.removeItem(at:storeURL)
        let notifier=SystemNotifier()
        if ask { notifier.log={ L("notifier: \($0)") }; notifier.start() }
        let controller=LeftoverSpacesController(env:.init(spaces:spaces,runner:{ runner },storeURL:storeURL,log:{ L($0) },
            notify:{ n in L("notice: \(n.title)\(n.actions.isEmpty ? "" : " [\(n.actions.map{ $0.kind.title }.joined(separator:","))]")"); if ask { notifier.show(n) } },
            blocked:{ nil }))
        var done=false, added: UInt64?
        func finish() {
            if let id=added,let now=read(),now.bi.contains(where:{ $0.id==id }) {
                L("test desktop \(id) still there: removing it with the plain remover")
                var cleaned=false
                runner.remove(ids:[id],token:builtIn) { r in L("cleanup: \(r)"); cleaned=true }
                let end=Date().addingTimeInterval(30)
                while !cleaned && Date()<end { RunLoop.main.run(until:Date().addingTimeInterval(0.1)) }
            }
            if let end=read() {
                L("final: builtIn=[\(desc(end.bi))] external=[\(desc(end.ext))]")
                let same=end.bi.map(\.id)==before.bi.map(\.id) && end.ext.map(\.id)==before.ext.map(\.id)
                let activeSame=end.bi.first(where:\.active)?.id==before.bi.first(where:\.active)?.id
                L(same ? "PASS: desktops identical to before" : "MISMATCH: desktops differ from before")
                L(activeSame ? "PASS: built-in current desktop is the same as before" : "NOTE: built-in current desktop changed")
            }
            done=true
        }
        runner.add(count:1,token:builtIn) { r in
            L("add on built-in: \(r)")
            guard case .success=r,let mid=read(),let new=mid.bi.first(where:{ s in !before.bi.contains{ $0.id==s.id } }) else { L("cannot identify the new desktop; nothing else is touched"); finish(); return }
            added=new.id
            L("after add: builtIn=[\(desc(mid.bi))] new=\(new.id) uuid=\(new.uuid != nil)")
            let batch=LeftoverBatch(displayToken:"dev-test-display",unpluggedAt:Date(),spaces:[LeftoverSpaceRef(id:new.id,uuid:new.uuid)],bootTime:LeftoverSpaces.bootTime())
            controller.injectForTest(batch)
            if ask {
                L("posting the real check; click 删除 on the notification (waiting up to 120 s)")
                controller.check(reason:"dev test")
                let end=Date().addingTimeInterval(120)
                while Date()<end {
                    RunLoop.main.run(until:Date().addingTimeInterval(0.2))
                    if let now=read(),!now.bi.contains(where:{ $0.id==new.id }),!runner.running { break }
                }
                Thread.sleep(forTimeInterval:0.5)
                finish()
            } else {
                controller.confirmed(batchID:batch.id,via:"dev test") { ok in
                    L("controller delete ok=\(ok)")
                    // --switch-test: also try the thumbnail click on its own: to another built-in desktop and back.
                    guard switchTest,let now=read(),let original=now.bi.first(where:\.active)?.id,let other=now.bi.first(where:{ !$0.active })?.id else { finish(); return }
                    runner.switchTo(id:other,token:builtIn) { r1 in
                        L("switch to \(other): \(r1)")
                        runner.switchTo(id:original,token:builtIn) { r2 in L("switch back to \(original): \(r2)"); finish() }
                    }
                }
            }
        }
        let deadline=Date().addingTimeInterval(200)
        while !done && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.1)) }
        if !done { L("TIMEOUT"); finish() }
        try? FileManager.default.removeItem(at:storeURL)
    }
}
