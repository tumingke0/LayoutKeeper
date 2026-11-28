// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import LayoutCore
import MacAdapters

/// A resolution switch waiting for 「保留这个分辨率？」. The preview is app-scoped: macOS itself undoes it if
/// LayoutKeeper quits or crashes, so doing nothing (or a crash) always ends in the old resolution.
struct ResolutionPreview {
    var display: UInt32
    var key: String
    var name: String
    var target: LiveMode
    var rollback: LiveMode
    var displays: Set<UInt32>
    var scope: DisplayArrangementIO.Scope
    var deadline: Date
}

/// 0.6.19 「分辨率」: save the current resolution of an external monitor and switch back to it by hand.
/// No automatic switch. Public CoreGraphics only (DisplayModeIO); nothing is sent to the monitor.
final class ResolutionController {
    static var confirmSeconds: TimeInterval { Model.arrangementConfirmSeconds }
    /// After 保留, the mode is read again this much later: another app may have changed it back.
    static let readBackDelay: TimeInterval=3
    private weak var model: Model?
    private(set) var preview: ResolutionPreview?
    private var timer: Timer?
    /// Screen events from our own switch are not plug-ins (see `Model.ownArrangementChange`).
    private(set) var modeGuard=SelfModeGuard()
    private let panel=ArrangementConfirmPanel()
    private var lastProbe: String?
    private var probeWork: DispatchWorkItem?
    var profile=Prefs.resolutionProfile() { didSet { Prefs.save(profile,key:Prefs.resolutionProfileKey) } }

    init(model: Model) { self.model=model }

    private func log(_ s: String) { model?.logRestore(s) }
    private func notify(_ title: String,_ detail: String? = nil,duration: TimeInterval = 4) {
        model?.notify?(UserNotice(title:title,detail:detail,duration:duration))
    }
    /// BetterDisplay, MonitorControl or Lunar running now.
    func conflicts() -> [String] { KeyTakeover.conflicts(running:NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }

    func busyReason() -> String? {
        if preview != nil { return lk("正在确认上一次切换") }
        guard let model else { return nil }
        if model.arrangementPreview != nil { return lk("正在确认上一次切换") }
        if model.busy { return lk("正在处理上一个操作") }
        if model.attachInProgress() { return lk("正在恢复窗口，稍后再试") }
        return nil
    }

    // MARK: Menu

    private struct Target { var live: LiveDisplay; var blocked: ResolutionIssue? }
    /// Connected external monitors with what blocks them (twins share a key and can't be told apart yet).
    private func externals() -> [Target] {
        let ext=DisplayArrangementIO.live().filter{ !$0.builtIn }.sorted{ $0.id<$1.id }
        let twins=ResolutionMatcher.twinKeys(ext.map(\.key))
        return ext.map{ Target(live:$0,blocked:ResolutionMatcher.blocked(mirrored:$0.mirrored,asleep:$0.asleep,twins:twins.contains($0.key))) }
    }
    func menu() -> ResolutionMenu? {
        guard !RenderMode.snapshot else { return nil }
        let ext=externals()
        guard !ext.isEmpty else { return nil }
        let displays=ext.map { t in
            ResolutionMenu.Display(id:t.live.id,name:t.live.name,current:DisplayModeIO.current(t.live.id)?.spec,
                                   saved:t.blocked == nil ? profile.entries[t.live.key]?.spec : nil,blocked:t.blocked)
        }
        return ResolutionMenu(displays:displays,busy:busyReason(),conflicts:conflicts())
    }
    func menuAction(_ id: String) {
        switch ResolutionMenu.parse(id) {
        case .save(let d): save(display:d)
        case .apply(let d): apply(display:d)
        case nil: break
        }
    }

    // MARK: Save

    func save(display id: UInt32) {
        guard let t=externals().first(where:{ $0.live.id==id }) else { notify(lk("没有保存分辨率"),ResolutionIssue.notConnected.message); return }
        if let why=t.blocked {
            log("resolution: save refused display=\(id) key=\(t.live.key) reason=\(why.code)")
            notify(lk("没有保存分辨率"),why.message); return
        }
        guard let cur=DisplayModeIO.current(id) else {
            log("resolution: save refused display=\(id) key=\(t.live.key) reason=no-current-mode")
            notify(lk("没有保存分辨率"),lk("读不到当前分辨率")); return
        }
        profile.entries[t.live.key]=SavedResolution(spec:cur.spec,name:t.live.name,savedAt:Date())
        log("resolution: saved key=\(t.live.key) mode=[\(cur.id)] \(cur.spec.logText) conflicts=\(conflicts())")
        notify(lk("已保存「%@」的分辨率", t.live.name),[cur.spec.label,ResolutionMenu.conflictHint(conflicts())].compactMap{ $0 }.joined(separator:"\n"))
    }

    // MARK: Apply → confirm → keep / revert

    func apply(display id: UInt32) {
        let tag="resolution: apply display=\(id)"
        if let why=busyReason() { log("\(tag) refused reason=busy (\(why))"); notify(lk("没有切换分辨率"),why); return }
        guard let t=externals().first(where:{ $0.live.id==id }) else { notify(lk("没有切换分辨率"),ResolutionIssue.notConnected.message); return }
        let name=t.live.name
        if let why=t.blocked { log("\(tag) key=\(t.live.key) refused reason=\(why.code)"); notify(lk("没有切换分辨率"),why.message); return }
        guard let saved=profile.entries[t.live.key]?.spec else { notify(lk("没有切换分辨率"),ResolutionIssue.noSaved.message); return }
        guard let current=DisplayModeIO.current(id) else { notify(lk("没有切换分辨率"),lk("读不到当前分辨率")); return }
        if current.spec.sameMode(as:saved) {
            log("\(tag) key=\(t.live.key) skipped: already \(saved.logText)")
            notify(lk("已经是 %@", saved.label),duration:3); return
        }
        let modes=DisplayModeIO.modes(id)
        let target: LiveMode
        switch ResolutionMatcher.match(saved,in:modes) {
        case .failure(let e):
            log("\(tag) key=\(t.live.key) refused reason=\(e.code) saved=\(saved.logText) offered=\(modes.count)")
            notify(lk("没有切换分辨率"),lk("「%@」现在不支持 %@，没有改动", name, saved.label),duration:5); return
        case .success(let m): target=m
        }
        let ids=Model.currentDisplayIDs()
        modeGuard.begin(displays:ids,label:"resolution-\(id)")
        var scope=DisplayArrangementIO.Scope.appOnly
        var outcome=DisplayModeIO.apply(target,display:id,scope:scope)
        if !outcome.ok,outcome.error != .failure,outcome.error != .cannotComplete,outcome.error != .illegalArgument {
            // Not expected. A session preview still reverts on the timeout; only a crash would not undo it.
            log("\(tag) app-only preview refused error=\(outcome.error!.rawValue); trying a session preview")
            scope = .session
            outcome=DisplayModeIO.apply(target,display:id,scope:scope)
        }
        // A successful preview stays covered until 保留 / 还原 is written (screen events keep arriving seconds later).
        if !outcome.ok { modeGuard.end(at:Date()) }
        log("\(tag) key=\(t.live.key) preview scope=\(scope.rawValue) from=[\(current.id)] \(current.spec.logText) to=[\(target.id)] \(target.spec.logText) result=\(outcome.ok ? "ok" : "error \(outcome.error!.rawValue)") attempts=\(outcome.attempts) conflicts=\(conflicts())")
        guard outcome.ok else {
            notify(lk("没有切换分辨率"),lk("macOS 拒绝了这次切换（错误 %@），屏幕没有变化", "\(outcome.error!.rawValue)"),duration:5); return
        }
        let p=ResolutionPreview(display:id,key:t.live.key,name:name,target:target,rollback:current,displays:ids,scope:scope,deadline:Date()+Self.confirmSeconds)
        preview=p
        timer?.invalidate()
        let timer=Timer(timeInterval:Self.confirmSeconds,repeats:false) { [weak self] _ in self?.revert(reason:"timeout") }
        self.timer=timer; RunLoop.main.add(timer,forMode:.common)
        var message=lk("「%@」已切换到 %@", name, target.spec.label)
        if let hint=ResolutionMenu.conflictHint(conflicts()) { message+="\n"+hint }
        panel.show(title:lk("保留这个分辨率？"),message:message,deadline:p.deadline,total:Self.confirmSeconds,
                   keep:{ [weak self] in self?.keep() },revert:{ [weak self] in self?.revert(reason:"user") })
    }
    /// 「保留」: write the same mode permanently (what System Settings stores), then check it stayed.
    func keep() {
        guard let p=preview else { return }
        finishPreview()
        modeGuard.begin(displays:p.displays,label:"resolution-\(p.display)")
        let o=DisplayModeIO.apply(p.target,display:p.display,scope:.permanent)
        modeGuard.end(at:Date())
        log("resolution: kept display=\(p.display) key=\(p.key) permanent result=\(o.ok ? "ok" : "error \(o.error!.rawValue)") attempts=\(o.attempts)")
        guard o.ok else {
            // The app-only preview would be undone at quit: say so instead of pretending it was kept.
            notify(lk("分辨率没能保存"),lk("macOS 拒绝写入（错误 %@）。退出 LayoutKeeper 后会变回原来的分辨率。", "\(o.error!.rawValue)"),duration:0); return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+Self.readBackDelay) { [weak self] in self?.readBack(p) }
    }
    /// Another display utility may change the resolution back right after we wrote it. Only a notice: never retried.
    private func readBack(_ p: ResolutionPreview) {
        guard let now=DisplayModeIO.current(p.display) else { return }
        let held=now.spec.sameMode(as:p.target.spec)
        log("resolution: read-back display=\(p.display) key=\(p.key) now=[\(now.id)] \(now.spec.logText) held=\(held)")
        guard !held else { return }
        let names=conflicts()
        notify(lk("「%@」的分辨率被改回去了", p.name),names.isEmpty ? lk("可能是其他软件改的。") : lk("可能是 %@ 改的，建议在它里面设置分辨率。", names.joined(separator:"、")),duration:6)
    }
    /// 「还原」, ×, Esc, the 15 s timeout, sleep, a display coming or going: back to the mode before the switch.
    func revert(reason: String) {
        guard let p=preview else { return }
        finishPreview()
        var line="resolution: reverted display=\(p.display) key=\(p.key) reason=\(reason)"
        modeGuard.begin(displays:p.displays,label:"resolution-\(p.display)")
        if Set(DisplayArrangementIO.live().map(\.id)).contains(p.display) {
            let o=DisplayModeIO.apply(p.rollback,display:p.display,scope:p.scope)
            line+=" to=[\(p.rollback.id)] \(p.rollback.spec.logText) result=\(o.ok ? "ok" : "error \(o.error!.rawValue)")"
            if !o.ok { DisplayArrangementIO.restorePermanent(); line+=" fallback=restore-permanent" }
        } else {
            DisplayArrangementIO.restorePermanent(); line+=" display-gone fallback=restore-permanent"
        }
        modeGuard.end(at:Date())
        log(line)
    }
    private func finishPreview() {
        timer?.invalidate(); timer=nil
        preview=nil
        panel.close()
    }

    // MARK: Screen events and the read-only probe

    /// A screen event that is not our own: a display came or went during the confirmation. Never commit then.
    func screensChanged() {
        if let p=preview,!(model?.ownArrangementChange() ?? false),Model.currentDisplayIDs() != p.displays { revert(reason:"displays-changed") }
        scheduleProbe(reason:"screens",after:2)
    }
    func scheduleProbe(reason: String,after delay: TimeInterval) {
        guard !RenderMode.snapshot else { return }
        probeWork?.cancel()
        let w=DispatchWorkItem { [weak self] in self?.probe(reason:reason) }
        probeWork=w
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:w)
    }
    /// Read only: every public mode of every display into the diagnostics log, once per change of displays or modes.
    func probe(reason: String) {
        let entries=DisplayArrangementIO.live().map { d in
            ResolutionProbe.Entry(id:d.id,key:d.key,builtIn:d.builtIn,current:DisplayModeIO.current(d.id),modes:DisplayModeIO.modes(d.id))
        }
        let sig=ResolutionProbe.signature(entries)
        guard sig != lastProbe else { return }
        lastProbe=sig
        model?.logRestoreLines(ResolutionProbe.lines(entries,reason:reason))
    }
}
