// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import SwiftUI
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

/// 「分辨率」: save the current resolution of an external monitor and switch back to it by hand (0.6.19), or when the
/// monitor is connected (0.6.20, per monitor: 自动 / 先问我 / 不处理, default 不处理).
/// Public CoreGraphics only (DisplayModeIO); nothing is sent to the monitor.
final class ResolutionController: ObservableObject {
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
    /// Mode lists already written to the log this launch (`ResolutionProbe.modesSignature`).
    private var listedModes=Set<String>()
    private var probeWork: DispatchWorkItem?
    @Published var profile=Prefs.resolutionProfile() { didSet { Prefs.save(profile,key:Prefs.resolutionProfileKey) } }
    /// An automatic switch is running (preview, check, permanent write): nothing else starts, windows wait for it.
    private var autoInFlight: (display: UInt32,key: String)?
    /// Connections already looked at (`key@uuid`): the automatic step runs once per connection, never again for a
    /// later manual change or a session retry. Forgotten when the monitor goes away.
    private var handled=Set<String>()
    /// A third-party utility hint is shown once per connection.
    private var hintedThirdParty=Set<String>()
    /// After the permanent write, the mode is read again this much later (a second time, to catch a slow change-back).
    static let secondReadBackDelay: TimeInterval=8
    /// An automatic switch checks the screen is alive and in the new mode this long after the app-only preview.
    static let autoVerifyDelay: TimeInterval=1.5

    init(model: Model) {
        self.model=model
        // 04-a: older keys become DisplayRefs (only the "key#UUID" form changes; plain keys are refs already).
        if !RenderMode.snapshot { let m=profile.migrated(live:DisplayRefReader.assignment()); if m != profile { profile=m } }
    }

    private func log(_ s: String) { model?.logRestore(s) }
    private func notify(_ title: String,_ detail: String? = nil,duration: TimeInterval = 4) {
        model?.notify?(UserNotice(title:title,detail:detail,duration:duration))
    }
    /// BetterDisplay, MonitorControl or Lunar running now.
    func conflicts() -> [String] { RenderMode.snapshot ? [] : KeyTakeover.conflicts(running:NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }

    func busyReason() -> String? {
        if preview != nil { return lk("正在确认上一次切换") }
        if autoInFlight != nil { return lk("正在处理上一个操作") }
        guard let model else { return nil }
        if model.arrangementPreview != nil { return lk("正在确认上一次切换") }
        if model.busy { return lk("正在处理上一个操作") }
        if model.attachInProgress() { return lk("正在恢复窗口，稍后再试") }
        return nil
    }

    // MARK: Menu

    struct Target { var live: LiveDisplay; var blocked: ResolutionIssue? }
    /// Connected external monitors with what blocks them (twins share a key and can't be told apart yet).
    func externals() -> [Target] {
        // 04-a: keyed by DisplayRef (the plain key unless a twin is connected); twins told apart only by UUID stay blocked.
        let (live,refs)=DisplayRefReader.live()
        let ext=live.filter{ !$0.builtIn }.sorted{ $0.id<$1.id }
        return ext.map{ Target(live:$0,blocked:ResolutionMatcher.blocked(mirrored:$0.mirrored,asleep:$0.asleep,twins:refs.isAmbiguous($0.uuid))) }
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
        watchHold(display:p.display,key:p.key,name:p.name,target:p.target.spec)
    }
    /// Another display utility may change the resolution back right after we wrote it. Read it again after 3 s and
    /// after 8 s. If it was changed back: one notice, never a retry, and an automatic monitor becomes 「先问我」.
    private func watchHold(display: UInt32,key: String,name: String,target: ResolutionSpec) {
        var reported=false
        for delay in [Self.readBackDelay,Self.secondReadBackDelay] {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                guard let self,!reported,let now=DisplayModeIO.current(display) else { return }
                let held=now.spec.sameMode(as:target)
                self.log("resolution: read-back after \(Int(delay))s display=\(display) key=\(key) now=[\(now.id)] \(now.spec.logText) held=\(held)")
                guard !held else { return }
                reported=true
                let downgraded=self.profile.downgradeAfterRevert(key:key)
                if downgraded { self.log("resolution: key=\(key) changed back by another app; policy auto -> ask") }
                let names=self.conflicts()
                var detail=names.isEmpty ? lk("可能是其他软件改的。") : lk("可能是 %@ 改的，建议在它里面设置分辨率。",names.joined(separator:"、"))
                if downgraded { detail+="\n"+lk("这块屏的分辨率设置已改成「先问我」。") }
                self.notify(lk("「%@」的分辨率被改回去了",name),detail,duration:6)
            }
        }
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
        forgetDisconnected()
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
    /// 0.6.19: a display's full mode list only when its content was not written before this launch.
    func probe(reason: String) {
        let entries=DisplayArrangementIO.live().map { d in
            ResolutionProbe.Entry(id:d.id,key:d.key,builtIn:d.builtIn,current:DisplayModeIO.current(d.id),modes:DisplayModeIO.modes(d.id))
        }
        let sig=ResolutionProbe.signature(entries)
        guard sig != lastProbe else { return }
        lastProbe=sig
        model?.logRestoreLines(ResolutionProbe.lines(entries,reason:reason,listed:listedModes))
        listedModes.formUnion(entries.map(ResolutionProbe.modesSignature))
    }
}

// MARK: - On connect (0.6.20)

extension ResolutionController {
    /// `key@uuid`: one physical connection of one monitor.
    private func token(_ d: LiveDisplay) -> String { "\(d.key)@\(d.uuid)" }

    /// Called by the reconnect flow after the screens settled and before windows are restored. Returns nil when the
    /// windows can be restored now (nothing to do, skipped, asked, or failed: the restore always goes on), or the
    /// number of seconds to wait while an automatic switch is still running.
    func beforeRestore() -> TimeInterval? {
        guard !RenderMode.snapshot else { return nil }
        if autoInFlight != nil { return 1 }
        if let until=model?.pausedUntil,until>Date() { log("resolution: connect skipped reason=paused"); return nil }
        let ext=externals()
        for t in ext where !handled.contains(token(t.live)) {
            handled.insert(token(t.live))
            let key=t.live.key, tag="resolution: connect display=\(t.live.id) key=\(key)"
            let policy=profile.policy(for:key)
            let current=DisplayModeIO.current(t.live.id)
            let saved=profile.entries[key]?.spec
            let decision=ResolutionConnect.decide(policy:policy,saved:saved,current:current?.spec,modes:policy == .off ? [] : DisplayModeIO.modes(t.live.id),
                                                  blocked:t.blocked,conflicts:conflicts())
            switch decision {
            case .skip(let why):
                log("\(tag) policy=\(policy.rawValue) skipped reason=\(why.code)")
                switch why {
                case .thirdParty(let names) where hintedThirdParty.insert(token(t.live)).inserted:
                    notify(lk("没有自动切换「%@」的分辨率",t.live.name),ResolutionMenu.conflictHint(names),duration:5)
                case .notOffered:
                    notify(lk("没有切换分辨率"),lk("「%@」现在不支持 %@，没有改动",t.live.name,saved?.label ?? ""),duration:5)
                default: break
                }
            case .ask(let mode):
                log("\(tag) policy=ask offered=[\(mode.id)] \(mode.spec.logText) now=\(current?.spec.logText ?? "unknown")")
                askToSwitch(t.live,saved:mode.spec,current:current?.spec)
            case .auto(let mode):
                guard let current else { continue }
                log("\(tag) policy=auto from=[\(current.id)] \(current.spec.logText) to=[\(mode.id)] \(mode.spec.logText)")
                startAuto(t.live,target:mode,rollback:current)
                return 1
            }
        }
        return nil
    }

    /// Back to "never looked at" for monitors that are gone, so plugging one in again counts as a new connection.
    func forgetDisconnected() {
        let online=Set(DisplayRefReader.live().displays.map(token))
        handled=handled.filter{ online.contains($0) }
        hintedThirdParty=hintedThirdParty.filter{ online.contains($0) }
    }

    private func askToSwitch(_ d: LiveDisplay,saved: ResolutionSpec,current: ResolutionSpec?) {
        let id=d.id
        model?.notify?(UserNotice(title:lk("要把「%@」切换到保存的分辨率吗？",d.name),
                                  detail:lk("现在是 %@，保存的是 %@。",current?.label ?? lk("读不到"),saved.label),
                                  actions:[UserNotice.Action(.switchResolution){ [weak self] in self?.apply(display:id) }],duration:15))
    }

    /// App-only preview first (macOS undoes it if we quit or crash), a check that the screen is alive and in the new
    /// mode, then the permanent write. No confirmation bar: the mode is one the user saved on this very monitor.
    private func startAuto(_ d: LiveDisplay,target: LiveMode,rollback: LiveMode) {
        let tag="resolution: auto display=\(d.id) key=\(d.key)"
        let ids=Model.currentDisplayIDs()
        autoInFlight=(d.id,d.key)
        modeGuard.begin(displays:ids,label:"resolution-auto-\(d.id)")
        var scope=DisplayArrangementIO.Scope.appOnly
        var outcome=DisplayModeIO.apply(target,display:d.id,scope:scope)
        if !outcome.ok,outcome.error != .failure,outcome.error != .cannotComplete,outcome.error != .illegalArgument {
            log("\(tag) app-only preview refused error=\(outcome.error!.rawValue); trying a session preview")
            scope = .session
            outcome=DisplayModeIO.apply(target,display:d.id,scope:scope)
        }
        log("\(tag) preview scope=\(scope.rawValue) result=\(outcome.ok ? "ok" : "error \(outcome.error!.rawValue)") attempts=\(outcome.attempts)")
        guard outcome.ok else {
            modeGuard.end(at:Date()); autoInFlight=nil
            notify(lk("没有切换分辨率"),lk("macOS 拒绝了这次切换（错误 %@），屏幕没有变化","\(outcome.error!.rawValue)"),duration:5)
            return
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+Self.autoVerifyDelay) { [weak self] in
            self?.finishAuto(d,target:target,rollback:rollback,scope:scope,ids:ids)
        }
    }
    private func finishAuto(_ d: LiveDisplay,target: LiveMode,rollback: LiveMode,scope: DisplayArrangementIO.Scope,ids: Set<UInt32>) {
        let tag="resolution: auto display=\(d.id) key=\(d.key)"
        defer { modeGuard.end(at:Date()); autoInFlight=nil }
        let online=Set(DisplayArrangementIO.live().map(\.id)).contains(d.id)
        let now=online ? DisplayModeIO.current(d.id) : nil
        guard online,let now,now.spec.sameMode(as:target.spec),Model.currentDisplayIDs() == ids else {
            // Not in the new mode, or a display came or went: undo it and leave the permanent setting alone.
            var line="\(tag) check failed online=\(online) now=\(now?.spec.logText ?? "unknown"); reverting"
            if online {
                let o=DisplayModeIO.apply(rollback,display:d.id,scope:scope)
                line+=" result=\(o.ok ? "ok" : "error \(o.error!.rawValue)")"
                if !o.ok { DisplayArrangementIO.restorePermanent(); line+=" fallback=restore-permanent" }
            } else { DisplayArrangementIO.restorePermanent(); line+=" display-gone fallback=restore-permanent" }
            log(line)
            notify(lk("没有切换分辨率"),lk("切换后屏幕状态不对，已还原"),duration:5)
            return
        }
        let o=DisplayModeIO.apply(target,display:d.id,scope:.permanent)
        log("\(tag) kept permanent result=\(o.ok ? "ok" : "error \(o.error!.rawValue)") attempts=\(o.attempts)")
        guard o.ok else {
            notify(lk("分辨率没能保存"),lk("macOS 拒绝写入（错误 %@）。退出 LayoutKeeper 后会变回原来的分辨率。","\(o.error!.rawValue)"),duration:0)
            return
        }
        notify(lk("已把「%@」切换到 %@",d.name,target.spec.label),duration:4)
        watchHold(display:d.id,key:d.key,name:d.name,target:target.spec)
    }
}

// MARK: - Settings

extension ResolutionController {
    struct Row: Identifiable, Equatable {
        var id: UInt32
        var key: String
        var name: String
        var current: ResolutionSpec?
        var saved: ResolutionSpec?
        var blocked: ResolutionIssue?
        var policy: ResolutionPolicy
    }
    func rows() -> [Row] {
        guard !RenderMode.snapshot else { return [] }
        return externals().map { t in
            Row(id:t.live.id,key:t.live.key,name:t.live.name,current:DisplayModeIO.current(t.live.id)?.spec,
                saved:profile.entries[t.live.key]?.spec,blocked:t.blocked,policy:profile.policy(for:t.live.key))
        }
    }
    func setPolicy(_ p: ResolutionPolicy,key: String) {
        profile.setPolicy(p,for:key)
        log("resolution: policy key=\(key) -> \(p.rawValue)")
    }
}

/// Settings → 显示器 → 分辨率: one row per connected external monitor.
struct ResolutionSettingsSection: View {
    @ObservedObject var controller: ResolutionController
    @State private var rows: [ResolutionController.Row]=[]
    var body: some View {
        Section(lk("分辨率")) {
            Text(lk("接上屏幕时先切到保存的分辨率，再恢复窗口。保存分辨率在菜单栏「分辨率」里。「自动」会先试用，确认屏幕正常再保存；BetterDisplay、MonitorControl、Lunar 在运行时，自动切换会跳过。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if rows.isEmpty {
                Text(lk("没有连接外接屏")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows) { r in
                VStack(alignment:.leading,spacing:2) {
                    HStack {
                        Text(r.name)
                        Spacer()
                        Picker(lk("接上时"),selection:Binding(get:{ controller.profile.policy(for:r.key) },set:{ controller.setPolicy($0,key:r.key); reload() })) {
                            ForEach(ResolutionPolicy.allCases,id:\.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu).fixedSize().disabled(r.saved == nil || r.blocked != nil)
                    }
                    Text(detail(r)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
            }
            if let hint=ResolutionMenu.conflictHint(controller.conflicts()) {
                Label(hint,systemImage:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(Tone.warning.color).fixedSize(horizontal:false,vertical:true)
            }
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)) { _ in DispatchQueue.main.asyncAfter(deadline:.now()+0.5) { reload() } }
        .onChange(of:controller.profile) { _,_ in reload() }
    }
    private func detail(_ r: ResolutionController.Row) -> String {
        if let why=r.blocked { return why.message }
        guard let saved=r.saved else { return lk("还没有保存分辨率。先在菜单栏「分辨率」里保存。") }
        return lk("现在：%@ · 已保存：%@",r.current?.label ?? lk("读不到"),saved.label)
    }
    private func reload() { rows=controller.rows() }
}
