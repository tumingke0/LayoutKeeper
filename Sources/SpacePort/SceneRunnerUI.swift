// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import LayoutCore
import MacAdapters

/// Runs 「场景」: quit apps (normal quit only, never forced), open apps, wait for their windows, put windows where the
/// chosen layout has them. One scene at a time; the run happens on a background queue with its own window reader.
final class SceneController: ObservableObject {
    static let quitWait: TimeInterval=5
    static let windowWait: TimeInterval=10
    static let settle: TimeInterval=3
    private weak var model: Model?
    @Published private(set) var scenes: [LayoutScene]=[]
    /// Set when scenes.json could not be read: nothing is written over it.
    @Published private(set) var loadProblem: String?
    @Published private(set) var running=false
    @Published private(set) var lastRunID: String?
    @Published private(set) var undoRecord: SceneUndo?
    private var lastEnd: Date?
    private let queue=DispatchQueue(label:"LayoutKeeper.scenes",qos:.userInitiated)
    private let mover: AXWindows={ let w=AXWindows(spaces:ReadOnlySpaces()); w.remoteSearchTotal=1; w.remoteSearchPerApp=0.3; w.writesApproved=true; return w }()
    private lazy var placer=WindowPlacer(windows:mover)

    init(model: Model) { self.model=model }

    /// Running, or finished moments ago: reopen restore, window memory and tidy stay out.
    var isActive: Bool { running || (lastEnd.map{ Date().timeIntervalSince($0)<Self.settle } ?? false) }

    // MARK: Storage (data folder/scenes.json)

    private var url: URL? { model?.layoutDirectory?.appendingPathComponent("scenes.json") }
    func load() {
        guard !RenderMode.snapshot,let url,FileManager.default.fileExists(atPath:url.path) else { return }
        do {
            let loaded=try SceneStore.decode(Data(contentsOf:url))
            // 04-a: screen keys become DisplayRefs; written back only when something changed.
            let live=DisplayRefReader.assignment()
            scenes=loaded.map{ $0.migrated(live:live) }; loadProblem=nil
            if scenes != loaded { persist() }
        }
        catch { loadProblem=lk("场景文件读不出来，没有改动它"); model?.logRestore("scenes: load failed (\(String(describing:error).prefix(80)))") }
    }
    private func persist() {
        guard loadProblem == nil,let url else { return }
        do { try VersionedStore.write(SceneStore.encode(scenes),to:url) }
        catch { model?.logRestore("scenes: write failed (\(String(describing:error).prefix(80)))") }
    }
    func save(_ scene: LayoutScene) {
        if let i=scenes.firstIndex(where:{ $0.id==scene.id }) { scenes[i]=scene } else { scenes.append(scene) }
        persist()
    }
    func delete(_ id: String) { scenes.removeAll{ $0.id==id }; persist() }

    // MARK: Names

    static func appURL(_ bundle: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) }
    static func appName(_ bundle: String) -> String {
        if let app=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first,let n=app.localizedName { return n }
        if let u=appURL(bundle) { return FileManager.default.displayName(atPath:u.path).replacingOccurrences(of:".app",with:"") }
        return bundle
    }
    static func runningBundles() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.filter{ $0.activationPolicy == .regular && !$0.isTerminated }.compactMap(\.bundleIdentifier))
    }

    // MARK: Menu

    func blockReason() -> String? {
        guard let model else { return nil }
        if running { return lk("有场景正在运行") }
        if model.busy || model.showingQuickRestore || model.autoSpaces.running || model.tidy.running || model.autoTile.isPlacing || model.ownArrangementChange() || model.resolution.busyReason() != nil { return lk("正在处理上一个操作") }
        if model.attachInProgress() { return lk("正在恢复窗口，稍后再试") }
        return nil
    }
    func menu() -> SceneMenu {
        SceneMenu(scenes:scenes.map{ SceneMenu.Entry(id:$0.id,name:$0.name,checked:$0.id==lastRunID) },block:blockReason(),canUndo:undoRecord != nil)
    }

    private func say(_ title: String,detail: String?=nil,undo: Bool=false,duration: TimeInterval=4) {
        let actions=undo ? [UserNotice.Action(.undo){ [weak self] in self?.undoLast() }] : []
        model?.notify?(UserNotice(title:title,detail:detail,actions:actions,duration:duration))
    }

    // MARK: Run

    func run(id: String,reason: String) {
        guard let scene=scenes.first(where:{ $0.id==id }) else { return }
        run(scene,reason:reason)
    }

    /// Where the layout's windows go: the saved windows and the visible frames to fit them in. A string: why not.
    private enum LayoutSource { case none, ready([SavedWindow],externalToken: String), problem(String) }
    private func layoutSource(_ l: SceneLayout) -> LayoutSource {
        guard l.kind != .none else { return .none }
        guard let model,let key=l.screen,let library=model.screenLibrary else { return .problem(lk("找不到这个布局")) }
        guard let monitor=model.currentExternalMonitor,monitor.storageKey==key || monitor.identity.key==key else { return .problem(lk("布局对应的屏幕没有接上")) }
        let token=monitor.runtimeDisplayToken
        switch l.kind {
        case .none: return .none
        case .current:
            guard let r=try? MonitorLayoutStore.load(from:library.currentURL(key)) else { return .problem(lk("这块屏幕尚未保存布局")) }
            return .ready(r.profile.windows,externalToken:token)
        case .named:
            guard let id=l.id,let r=try? MonitorLayoutStore.load(from:library.namedDirectory(key).appendingPathComponent("\(id).json")) else { return .problem(lk("找不到这个布局")) }
            return .ready(r.profile.windows,externalToken:token)
        case .live:
            if let u=model.liveRecordURL(key),let live=LiveRecordStore.load(from:u),!live.windows.isEmpty { return .ready(live.windows,externalToken:token) }
            guard let r=try? MonitorLayoutStore.load(from:library.currentURL(key)) else { return .problem(lk("这块屏幕尚未保存布局")) }
            return .ready(r.profile.windows,externalToken:token)
        }
    }

    func run(_ scene: LayoutScene,reason: String) {
        if let why=blockReason() { say(why); return }
        guard let model else { return }
        let steps=ScenePlanner.steps(scene,running:Self.runningBundles())
        let source=layoutSource(scene.layout)
        let set=WindowMemory.screenSetKey(RelaunchRestore.displays().map(\.key)) ?? "unknown"
        let trusted=model.trusted
        running=true
        model.logRestore("scenes: run \(RestoreLog.hash(scene.id)) (\(reason)) steps=\(steps.count)")
        queue.async { [weak self] in
            guard let self else { return }
            var outcome=SceneOutcome(total:steps.count)
            var quit=[String](), opened=[String](), moves: TidyRecord?
            for step in steps {
                switch step {
                case .quit(let b):
                    if self.quitApp(b) { outcome.succeeded(); quit.append(b) } else { outcome.failed(lk("「%@」没有退出",Self.appName(b))) }
                case .open(let b):
                    if self.openApp(b) { outcome.succeeded(); opened.append(b) } else { outcome.failed(lk("「%@」打不开",Self.appName(b))) }
                case .layout:
                    for b in self.waitForWindows(opened) { outcome.note(lk("「%@」10 秒内没有出窗口",Self.appName(b))) }
                    switch source {
                    case .none: outcome.succeeded()
                    case .problem(let why): outcome.failed(why)
                    case .ready(let saved,let token):
                        guard trusted else { outcome.failed(lk("需要辅助功能权限")); break }
                        let r=self.placeLayout(saved,externalToken:token,set:set)
                        moves=r.record
                        if r.failed==0 { outcome.succeeded() } else { outcome.failed(lk("%@ 个窗口没摆好","\(r.failed)")) }
                        if r.unplaced>0 { outcome.note(lk("%@ 个布局里的窗口现在没开","\(r.unplaced)")) }
                    }
                }
            }
            // No layout step: still wait for the opened apps, so the result can say which showed no window.
            if !steps.contains(where:{ if case .layout=$0 { return true }; return false }) {
                for b in self.waitForWindows(opened) { outcome.note(lk("「%@」10 秒内没有出窗口",Self.appName(b))) }
            }
            let undo=SceneUndo(sceneName:scene.name,quit:quit,opened:opened,moves:moves)
            DispatchQueue.main.async {
                self.running=false; self.lastEnd=Date(); self.lastRunID=scene.id
                if !undo.isEmpty { self.undoRecord=undo }
                model.logRestore("scenes: done \(outcome.done)/\(outcome.total) notes=\(outcome.notes.count) quit=\(quit.count) opened=\(opened.count) moved=\(moves?.moves.count ?? 0)")
                self.say(outcome.title(scene.name),detail:outcome.detail,undo:!undo.isEmpty,duration:10)
            }
        }
    }

    /// Normal quit (the app may ask to save documents, or refuse). Never forced.
    private func quitApp(_ bundle: String) -> Bool {
        let apps=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).filter{ $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
        guard !apps.isEmpty else { return true }
        for a in apps { _=a.terminate() }
        let deadline=Date().addingTimeInterval(Self.quitWait)
        while Date()<deadline {
            if apps.allSatisfy(\.isTerminated) { return true }
            Thread.sleep(forTimeInterval:0.2)
        }
        return apps.allSatisfy(\.isTerminated)
    }
    private func openApp(_ bundle: String) -> Bool {
        guard let url=Self.appURL(bundle) else { return false }
        let done=DispatchSemaphore(value:0); var ok=false
        let config=NSWorkspace.OpenConfiguration(); config.activates=false
        NSWorkspace.shared.openApplication(at:url,configuration:config) { app,error in ok=(app != nil && error == nil); done.signal() }
        return done.wait(timeout:.now()+15) == .success && ok
    }
    /// Waits (together, up to 10 s) until each app shows an ordinary window. Returns the apps that showed none.
    private func waitForWindows(_ bundles: [String]) -> [String] {
        var waiting=Set(bundles)
        let deadline=Date().addingTimeInterval(Self.windowWait)
        while !waiting.isEmpty && Date()<deadline {
            for b in waiting {
                guard let app=NSRunningApplication.runningApplications(withBundleIdentifier:b).first else { continue }
                let shown=(try? mover.scan(onlyPID:app.processIdentifier,inspectionBudget:1))?.windows.contains{ $0.ordinary && !$0.minimized } ?? false
                if shown { waiting.remove(b) }
            }
            if !waiting.isEmpty { Thread.sleep(forTimeInterval:0.5) }
        }
        return bundles.filter{ waiting.contains($0) }
    }
    private func placeLayout(_ saved: [SavedWindow],externalToken: String,set: String) -> (record: TidyRecord?,failed: Int,unplaced: Int) {
        guard let snapshot=try? mover.scan(selectedDisplayToken:externalToken,inspectionBudget:4) else { return (nil,saved.count,0) }
        let external=snapshot.displays.first{ $0.token==externalToken }?.visible
        let builtIn=snapshot.displays.first{ $0.role == .builtIn }?.visible
        let usable=snapshot.windows.filter{ $0.ordinary && !$0.minimized && !$0.fullScreen && $0.spaceIDs.count==1 }
        let plan=SceneLayoutPlan.plan(saved:saved,windows:usable,external:external,builtIn:builtIn)
        var record=[TidyRecord.Move](), failed=0
        for m in plan.moves {
            switch placer.place(m.window,to:m.target) {
            case .placed: record.append(TidyRecord.Move(token:m.window.token,bundleID:m.window.selector.bundleID,startedAt:m.window.processStartedAt,original:m.window.frame,placed:m.target))
            case .alreadyThere: break
            case .userMoved,.failed: failed+=1
            }
        }
        return (record.isEmpty ? nil : TidyRecord(screenSet:set,moves:record,at:Date()),failed,plan.unplaced)
    }

    // MARK: Screen connected

    private var gate=SceneConnectGate()
    /// Called by the reconnect flow once the screens settled. nil: no scene for this screen, restore as usual.
    /// Otherwise the log note and what to do once the attach session is closed (the scene replaces the restore).
    func takeOver(key: String,screenName: String) -> (note: String,start: () -> Void)? {
        guard loadProblem == nil else { return nil }
        switch gate.decide(key,scenes:scenes,at:Date()) {
        case .none: return nil
        case .recentlyRan(let s):
            return ("scene \(RestoreLog.hash(s.id)) ran less than 60s ago",{})
        case .run(let s):
            return ("scene \(RestoreLog.hash(s.id)) runs instead of restore",{ [weak self] in self?.run(s,reason:"connect") })
        case .ask(let s):
            return ("scene \(RestoreLog.hash(s.id)) asked instead of restore",{ [weak self] in
                self?.model?.notify?(UserNotice(title:lk("接上了「%@」，要运行场景「%@」吗？",screenName,s.name),
                                                actions:[UserNotice.Action(.runScene){ [weak self] in self?.run(id:s.id,reason:"connect ask") }],duration:60))
            })
        }
    }

    // MARK: Undo

    func undoLast() {
        guard let u=undoRecord else { return }
        if let why=blockReason() { say(why); return }
        let sameScreens=u.moves.map{ $0.screenSet == (WindowMemory.screenSetKey(RelaunchRestore.displays().map(\.key)) ?? "unknown") } ?? true
        running=true
        model?.logRestore("scenes: undo")
        queue.async { [weak self] in
            guard let self else { return }
            var restored=0
            if let moves=u.moves,sameScreens,let snapshot=try? self.mover.scan(inspectionBudget:4) {
                for (w,to) in moves.undoPlan(windows:snapshot.windows).restore {
                    if case .placed=self.placer.place(w,to:to) { restored+=1 }
                }
            }
            for b in u.quit { _=self.openApp(b) }
            DispatchQueue.main.async {
                self.running=false; self.lastEnd=Date(); self.undoRecord=nil; self.lastRunID=nil
                self.model?.logRestore("scenes: undo windows=\(restored) reopened=\(u.quit.count)")
                let stillOpen=u.opened.filter{ !NSRunningApplication.runningApplications(withBundleIdentifier:$0).isEmpty }
                if !stillOpen.isEmpty { self.offerToClose(stillOpen) }
                self.say(lk("已回到运行场景之前"),detail:sameScreens ? nil : lk("屏幕变过，窗口没有挪回去"))
            }
        }
    }
    /// The apps this run opened: closing them is asked, never assumed.
    private func offerToClose(_ bundles: [String]) {
        let alert=NSAlert()
        alert.messageText=lk("要退出这次打开的应用吗？")
        alert.informativeText=bundles.map(Self.appName).joined(separator:"、")
        alert.addButton(withTitle:lk("退出"))
        alert.addButton(withTitle:lk("保留"))
        NSApp.activate(ignoringOtherApps:true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for b in bundles { for a in NSRunningApplication.runningApplications(withBundleIdentifier:b) where a.activationPolicy == .regular { _=a.terminate() } }
    }
}
