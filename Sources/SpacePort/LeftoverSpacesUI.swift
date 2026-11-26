// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import LayoutCore
import MacAdapters

/// Remembers the desktops an unplugged monitor left on the built-in display and, after another monitor was attached and
/// restored, asks once whether to delete them (see `LeftoverSpaces` for the rules). Deletes only after the user clicks
/// 删除, re-checking everything first; every skip is written to the restore log with its reason.
final class LeftoverSpacesController {
    struct Blocked { var log: String; var user: String }
    struct Env {
        var spaces: ReadOnlySpaces
        var runner: () -> AutoSpacesRunner
        var storeURL: URL?
        var log: (String) -> Void
        var notify: (UserNotice) -> Void
        /// nil when LayoutKeeper may offer / delete now.
        var blocked: () -> Blocked?
        /// Runtime tokens of windows the last restore tried to move and put back (or never moved).
        var failedTokens: () -> Set<String> = { [] }
        /// Runs the automatic restore again; false when it can't run now.
        var retryRestore: () -> Bool = { false }
    }
    static let checkDelay: TimeInterval=3
    /// 0.6.18: while a batch is held up by windows, check again this often (no retry limit) and whenever desktops or
    /// windows change (`environmentChanged`, debounced).
    static let retryInterval: TimeInterval=60
    static let changeDelay: TimeInterval=2

    private let env: Env
    private(set) var store: LeftoverStore
    /// Batches already offered (or found not offerable for a lasting reason) since the current external display arrived.
    private var settled=Set<String>()
    private var settledFor: String?
    private var timer: Timer?
    private var evaluating=false
    /// Set when an attach session ended; checks driven by changes only run then (never mid-attach or after an unplug).
    private var armed=false
    /// Batches whose "still has windows" notice was shown / whose blockers got one more restore, since this display arrived.
    private var blockedNotified=Set<String>()
    private var restoreRetried=Set<String>()
    private var lastLogged=""

    init(env: Env) {
        self.env=env
        store=env.storeURL.map{ LeftoverSpaces.load(from:$0) } ?? LeftoverStore()
    }
    private func log(_ s: String) { env.log("leftover: "+s) }
    private func persist() {
        guard let url=env.storeURL else { return }
        do { try LeftoverSpaces.save(store,to:url) } catch { log("save failed (\(error))") }
    }
    /// Must run on the main thread (NSScreen).
    static func displayTokens() -> (builtIn: String?,external: String?) {
        let d=MacEnvironment.displays(), e=d.filter{ $0.role == .external }
        return (d.first{ $0.role == .builtIn }?.token,e.count==1 ? e[0].token : nil)
    }

    // MARK: recording and pruning

    /// The unplug settled (macOS has moved the desktops). `displayToken`: the monitor that just left.
    func recordUnplug(before: SpaceCensus,displayToken: String?) {
        cancelTimer(); armed=false
        guard let displayToken else { log("unplug not recorded: the monitor that left is unknown"); return }
        guard let builtIn=Self.displayTokens().builtIn else { log("unplug not recorded: no built-in display"); return }
        guard let spaces=try? env.spaces.spaces(displays:MacEnvironment.displays()) else { log("unplug not recorded: Spaces unreadable"); return }
        guard let batch=LeftoverSpaces.makeBatch(before:before,after:spaces,builtInToken:builtIn,displayToken:displayToken,at:Date(),bootTime:LeftoverSpaces.bootTime()) else {
            log("unplug left no desktop on the built-in display (\(RestoreLog.d(displayToken)))"); return
        }
        store=LeftoverSpaces.record(batch,in:store); persist()
        let noUUID=batch.spaces.filter{ $0.uuid == nil }.count
        log("recorded batch \(RestoreLog.d(displayToken)) desktops=\(batch.spaces.map(\.id))\(noUUID>0 ? " withoutUUID=\(noUUID)" : "") batches=\(store.batches.count)")
    }
    /// Drops batches their monitor took back and desktops deleted outside LayoutKeeper. Cheap when there is nothing stored.
    func prune(reason: String) {
        guard !store.batches.isEmpty,let builtIn=Self.displayTokens().builtIn,
              let spaces=try? env.spaces.spaces(displays:MacEnvironment.displays()) else { return }
        let r=LeftoverSpaces.prune(store,spaces:spaces,builtInToken:builtIn,bootTime:LeftoverSpaces.bootTime())
        guard r.store != store else { return }
        store=r.store; persist()
        for n in r.notes { log("\(n) (\(reason))") }
    }

    /// Developer test only (--test-leftover-cleanup): stores a made-up batch.
    func injectForTest(_ batch: LeftoverBatch) { store=LeftoverSpaces.record(batch,in:store); persist() }

    // MARK: offering

    /// Called when an attach session ended (restore and any auto-add of desktops are done).
    func scheduleCheck(reason: String) {
        cancelTimer()
        let ext=Self.displayTokens().external
        if ext != settledFor { settled=[]; blockedNotified=[]; restoreRetried=[]; settledFor=ext }
        guard !store.batches.isEmpty else { armed=false; return }
        armed=true
        schedule(after:Self.checkDelay,reason:reason)
    }
    /// Desktops or windows changed (space watcher, live record). Re-checks a held-up batch soon after things settle.
    func environmentChanged(reason: String) {
        guard armed,!store.batches.isEmpty,store.batches.contains(where:{ !settled.contains($0.id) }) else { return }
        guard Self.displayTokens().external == settledFor else { return }
        schedule(after:Self.changeDelay,reason:"changed: "+reason)
    }
    func cancelTimer() { timer?.invalidate(); timer=nil }
    private func schedule(after delay: TimeInterval,reason: String) {
        cancelTimer()
        let t=Timer(timeInterval:delay,repeats:false) { [weak self] _ in self?.check(reason:reason) }
        timer=t; RunLoop.main.add(t,forMode:.common)
    }
    private func retryLater(_ reason: String) {
        guard armed else { return }
        schedule(after:Self.retryInterval,reason:"retry")
    }
    /// Logs a line unless it repeats the previous one (rechecks run on every change).
    private func logOnce(_ s: String) { guard s != lastLogged else { return }; lastLogged=s; log(s) }
    func check(reason: String) {
        prune(reason:"check")
        guard !store.batches.isEmpty else { return }
        guard Self.displayTokens().external != nil else { log("check skipped (\(reason)): not exactly one external display"); return }
        if let b=env.blocked() { logOnce("check skipped: \(b.log)"); if b.log.hasPrefix("busy") { retryLater(reason) }; return }
        guard !evaluating else { log("check skipped (\(reason)): a check is already running"); return }
        let open=store.batches.filter{ !settled.contains($0.id) }
        guard !open.isEmpty else { return }
        evaluating=true
        evaluate(ignoreDismissed:false,only:nil) { [weak self] results,info,blockersFor in
            guard let self else { return }
            self.evaluating=false
            guard let results else { self.logOnce("check skipped: \(info)"); return }
            var transient=false
            for (batch,r) in results {
                switch r {
                case .success(let plan): self.lastLogged=""; self.ask(batch,plan,info:info); return
                case .failure(let skip):
                    var line="batch \(RestoreLog.d(batch.displayToken)) not offered: \(skip) [\(info)]"
                    if case .hasWindows(let positions)=skip {
                        let blockers=blockersFor(positions)
                        line+=" blockers=[\(LeftoverSpaces.blockersLog(blockers))]"
                        self.logOnce(line+" (\(reason))")
                        self.held(batch,blockers)
                    } else { self.logOnce(line+" (\(reason))") }
                    if skip.transient { transient=true } else { self.settled.insert(batch.id) }
                }
            }
            if transient { self.retryLater(reason) }
        }
    }
    /// Reads Spaces on main, window occupancy off main (CGWindowList + AX), then plans on main. `results` newest batch first;
    /// nil when the displays or Spaces could not be read (`info` says why). `info` otherwise summarises what was read.
    private func evaluate(ignoreDismissed: Bool,only: String?,_ done: @escaping ([(LeftoverBatch,Result<LeftoverPlan,LeftoverSkip>)]?,String,_ blockers: ([Int]) -> [LeftoverSpaces.Blocker]) -> Void) {
        guard Self.displayTokens().builtIn != nil else { return done(nil,"no built-in display",{ _ in [] }) }
        let backend=env.spaces
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let occupants=SpaceOccupancy.occupants(spaces:backend)
            let occupied=occupants.map{ Set($0.map(\.space)) }
            let minimized=SpaceOccupancy.minimizedWithoutSpace(spaces:backend)
            DispatchQueue.main.async {
                guard let self else { return }
                let t=Self.displayTokens()
                guard let builtIn=t.builtIn,let spaces=try? backend.spaces(displays:MacEnvironment.displays()) else { return done(nil,"Spaces unreadable",{ _ in [] }) }
                let boot=LeftoverSpaces.bootTime()
                let batches=self.store.batches.reversed().filter{ only == nil ? !self.settled.contains($0.id) : $0.id == only }
                // busyDesktops: desktops (any display) holding at least one window; the blocking ones are listed per batch.
                let info="busyDesktops=\(occupied.map{ "\($0.count)" } ?? "unreadable") minimizedUnknown=\(minimized.map(String.init) ?? "unreadable")"
                done(batches.map{ ($0,LeftoverSpaces.plan($0,spaces:spaces,builtInToken:builtIn,externalToken:t.external,occupied:occupied,minimizedUnknown:minimized,bootTime:boot,ignoreDismissed:ignoreDismissed)) },info,
                     { LeftoverSpaces.blockers(positions:$0,spaces:spaces,builtInToken:builtIn,occupants:occupants ?? []) })
            }
        }
    }
    /// A batch is held up by windows. If they are exactly windows the last restore failed to move, restore once more
    /// first (they belong on the external display); otherwise say once which desktop still has what.
    private func held(_ batch: LeftoverBatch,_ blockers: [LeftoverSpaces.Blocker]) {
        let tokens=Set(blockers.flatMap(\.tokens)), failed=env.failedTokens()
        if !tokens.isEmpty,tokens.isSubset(of:failed),!restoreRetried.contains(batch.id) {
            restoreRetried.insert(batch.id)
            if env.retryRestore() {
                log("blockers are windows the last restore put back: restored again, will check after")
                schedule(after:Self.checkDelay,reason:"after restore retry"); return
            }
            log("blockers are windows the last restore put back, but restore can't run now")
        }
        guard !blockedNotified.contains(batch.id),!blockers.isEmpty,!batch.dismissed else { return }
        blockedNotified.insert(batch.id)
        log("told the user which desktop still has windows")
        env.notify(UserNotice(title:LeftoverSpaces.blockedText(blockers),duration:8))
    }
    static func title(_ n: Int) -> String { lk("上一块屏留下了 %@ 个空桌面", "\(n)") }
    static var detail: String { lk("在内置屏上，里面没有窗口。删掉后，那块屏再接上时会自动补回。") }
    private func ask(_ batch: LeftoverBatch,_ plan: LeftoverPlan,info: String) {
        settled.insert(batch.id)
        let id=batch.id, n=plan.ids.count
        log("asking about batch \(RestoreLog.d(batch.displayToken)) desktops=\(plan.ids) [\(info)]")
        var notice=UserNotice(title:Self.title(n),detail:Self.detail,actions:[UserNotice.Action(.removeLeftoverSpaces) { [weak self] in self?.confirmed(batchID:id,via:"notification") }],duration:0)
        // Clicking the notification itself, or the menu item when banners are off, asks again in a dialog.
        notice.open={ [weak self] in self?.confirmWithAlert(batchID:id,count:n) }
        notice.onUserDismiss={ [weak self] in self?.dismiss(batchID:id) }
        env.notify(notice)
    }
    func dismiss(batchID: String) {
        guard let i=store.batches.firstIndex(where:{ $0.id == batchID }) else { return }
        store.batches[i].dismissed=true; persist()
        log("user closed the notice: batch \(RestoreLog.d(store.batches[i].displayToken)) will not be asked again")
    }
    private func confirmWithAlert(batchID: String,count: Int) {
        let alert=NSAlert()
        alert.messageText=lk("删除上一块屏留下的 %@ 个空桌面？", "\(count)")
        alert.informativeText=Self.detail
        alert.addButton(withTitle:lk("删除")); alert.addButton(withTitle:lk("取消"))
        NSApp.activate(ignoringOtherApps:true)
        if alert.runModal() == .alertFirstButtonReturn { confirmed(batchID:batchID,via:"dialog") } else { log("dialog cancelled (batch kept, may be asked at the next attach)") }
    }

    // MARK: deleting

    /// The user clicked 删除. Everything is checked again; nothing is deleted when anything changed.
    func confirmed(batchID: String,via: String,completion: ((Bool) -> Void)?=nil) {
        log("delete clicked (\(via))")
        func fail(_ log: String,_ user: String) {
            self.log("not deleted: \(log)")
            env.notify(UserNotice(title:lk("没有删除：%@", user),duration:6))
            completion?(false)
        }
        if let b=env.blocked() { return fail(b.log,b.user) }
        guard store.batches.contains(where:{ $0.id == batchID }) else { return fail("batch no longer recorded",lk("桌面已变化")) }
        evaluate(ignoreDismissed:true,only:batchID) { [weak self] results,info,_ in
            guard let self else { return }
            guard let results,let (batch,r)=results.first else { return fail("re-check failed (\(info))",lk("桌面已变化")) }
            let plan: LeftoverPlan
            switch r {
            case .failure(let skip): return fail("\(skip) [\(info)]",skip.userText)
            case .success(let p): plan=p
            }
            guard let builtIn=Self.displayTokens().builtIn else { return fail("no built-in display",lk("桌面已变化")) }
            if let b=self.env.blocked() { return fail(b.log,b.user) }
            self.log("remove start batch \(RestoreLog.d(batch.displayToken)) ids=\(plan.ids) returnTo=\(plan.activeBuiltIn.map(String.init) ?? "-")")
            self.env.runner().remove(ids:plan.ids,token:builtIn,returnTo:plan.activeBuiltIn) { [weak self] result,back in
                guard let self else { return }
                switch result {
                case .success(let n):
                    self.log("removed \(n) of \(plan.ids.count); switch back: \(back)")
                    self.store.batches.removeAll{ $0.id == batchID }; self.persist()
                    self.env.notify(UserNotice(title:lk("已删除 %@ 个空桌面", "\(n)"),duration:4))
                    completion?(true)
                case .failure(let e):
                    self.log("remove failed (\(e.description.prefix(160))); switch back: \(back)")
                    // Never ask about a half-deleted batch again; the rest stays as it is.
                    if let i=self.store.batches.firstIndex(where:{ $0.id == batchID }) { self.store.batches[i].dismissed=true; self.persist() }
                    self.prune(reason:"after failed remove")
                    self.env.notify(UserNotice(title:lk("没有删除：%@", e.description),duration:6))
                    completion?(false)
                }
            }
        }
    }
}

extension Model {
    /// Why leftover desktops can't be offered or deleted right now (nil = fine). Needs shared mode with auto-add on,
    /// because the monitor that left gets its desktops back only through auto-add once they are deleted.
    var leftoverBlocked: LeftoverSpacesController.Blocked? {
        if !trusted { return .init(log:"no Accessibility permission",user:lk("没有辅助功能权限")) }
        if !sharedModeActive { return .init(log:"not shared mode",user:lk("现在不是共用模式")) }
        if !autoAddSpaces { return .init(log:"auto-add desktops is off",user:lk("自动补桌面已关闭")) }
        if !SeparateSpaces.enabled { return .init(log:"Displays have separate Spaces is off",user:AutoSpaces.Blocker.separateSpacesOff.description) }
        if busy || showingQuickRestore || autoSpaces.running { return .init(log:"busy (\(busyText); autoSpaces.running=\(autoSpaces.running))",user:lk("上一次操作还没结束")) }
        return nil
    }
    func makeLeftoverSpaces() -> LeftoverSpacesController {
        LeftoverSpacesController(env:.init(
            spaces:spaces,
            runner:{ [unowned self] in self.autoSpaces },
            storeURL:RenderMode.snapshot || layoutStorageOverride != nil ? nil : layoutDirectory?.appendingPathComponent("live",isDirectory:true).appendingPathComponent(LeftoverSpaces.fileName),
            log:{ [weak self] in self?.logRestore($0) },
            notify:{ [weak self] in self?.notify?($0) },
            blocked:{ [weak self] in self?.leftoverBlocked },
            failedTokens:{ [weak self] in
                Set((self?.lastRestoreJournal?.entries ?? []).filter{ [.rolledBack,.notMoved].contains($0.state) }.map(\.before.token))
            },
            retryRestore:{ [weak self] in
                guard let self,self.quickBlocker(needsLayout:true) == nil else { return false }
                if let notice=self.restoreNotice(self.directRestore(.automatic),trigger:.automatic) { self.notify?(notice) }
                return true
            }))
    }
}
