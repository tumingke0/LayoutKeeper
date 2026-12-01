// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import LayoutCore
import MacAdapters

/// Remembers the desktops an unplugged monitor left on the built-in display and, after another monitor was attached and
/// restored, asks once whether to delete them (see `LeftoverSpaces` for the rules). With 「多出的空桌面」 set to 自动删除
/// (`LeftoverCleanup.auto`) a whole empty batch is deleted without asking, but only after an attach session that ran the
/// automatic restore; otherwise it deletes only after the user clicks 删除. Everything is re-checked right before
/// deleting; every skip is written to the restore log with its reason.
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
        /// The restore result notice still showing (a prompt right after it joins it instead of replacing it).
        var recentRestoreNotice: () -> UserNotice? = { nil }
        /// 设置 → 布局 → 「多出的空桌面」.
        var mode: () -> LeftoverCleanup = { .ask }
    }
    static let checkDelay: TimeInterval=3
    /// 0.6.18: while a batch is held up by windows, check again (0.6.19: backing off, `LeftoverSpaces.retryDelay`) and
    /// whenever desktops or windows change (`environmentChanged`, debounced).
    static let changeDelay: TimeInterval=2
    /// An automatic delete this soon after a restore result is added to that notice (the prompt is always its own notice).
    static let mergeWindow: TimeInterval=30
    /// Unanswered prompt: ask once more after this long (and again at the next attach).
    static let reminderDelay: TimeInterval=30*60
    /// Never two prompts for the same batch closer than this (several attach sessions in a row).
    static let reaskGap: TimeInterval=120
    static let launchDelay: TimeInterval=10
    /// The user is on a leftover desktop: switch them off it only this soon after the attach session ended (later it
    /// would be a surprise), and only once per batch and arrival.
    static let switchWindow: TimeInterval=120
    /// After switching away, check again this soon (the switch is verified by the runner before it returns).
    static let switchSettle: TimeInterval=0.5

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
    /// Last line logged per channel (`logOnce`).
    private var lastLogged=[String:String]()
    /// Rechecks in a row that found nothing new (backoff of `retryLater`).
    private var retries=0
    /// The batches that may be deleted now (together): shown as a menu item until deleted, closed with × or no longer offerable.
    private var offer: (key: String,batchIDs: [String],count: Int)?
    private var offerLogged=false
    private var lastAsked=[String:Date]()
    private var reminded=Set<String>()
    private var reminderTimer: Timer?
    /// When the attach session of the current arrival ended with an automatic restore (nil: not this arrival, e.g. launch).
    /// Auto mode deletes and the switch away happens only then.
    private var restoreEndedAt: Date?
    /// Groups (sorted batch ids) whose desktop the user was switched off since this display arrived.
    private var switched=Set<String>()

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
        cancelTimer(); armed=false; clearOffer("monitor unplugged"); cancelReminder(); restoreEndedAt=nil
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
        if let o=offer,!o.batchIDs.allSatisfy({ id in store.batches.contains{ $0.id == id } }) { clearOffer("batch gone (\(reason))"); cancelReminder() }
    }

    /// Developer test only (--test-leftover-cleanup): stores a made-up batch.
    func injectForTest(_ batch: LeftoverBatch) { store=LeftoverSpaces.record(batch,in:store); persist() }

    // MARK: offering

    /// Called when an attach session ended (restore and any auto-add of desktops are done), and once at launch.
    /// `restoreRan`: the session ended with an automatic restore.
    func scheduleCheck(reason: String,restoreRan: Bool=false) {
        cancelTimer()
        let ext=Self.displayTokens().external
        // 0.6.18: every attach is a new arrival (same monitor plugged in again too): forget what was asked and checked,
        // so an unanswered batch is asked about again. Only the user's × (`dismissed`) stops that.
        let newDisplay=ext != settledFor
        if newDisplay { settledFor=ext; clearOffer("another monitor") }
        if restoreRan { restoreEndedAt=Date() } else if newDisplay || reason.hasPrefix("attach") { restoreEndedAt=nil }
        settled=[]; blockedNotified=[]; restoreRetried=[]; reminded=[]; switched=[]; retries=0; cancelReminder()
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
    /// 0.6.19: held up again: check after 1, then 5, then every 15 minutes (`LeftoverSpaces.retryDelay`). Changes to
    /// desktops or windows still check sooner; a new outcome starts the backoff over.
    private func retryLater(_ reason: String) {
        guard armed else { return }
        let delay=LeftoverSpaces.retryDelay(attempt:retries); retries+=1
        schedule(after:delay,reason:"retry")
    }
    /// Logs `line` (plus `suffix`, e.g. the reason or what was read) unless `line` repeats the previous one of `channel`.
    /// 0.6.19: the suffix is not compared, so rechecks alternating between (retry) and (changed: windows) stay quiet.
    /// A new line restarts the retry backoff.
    @discardableResult
    private func logOnce(_ line: String,suffix: String="",channel: String="check") -> Bool {
        guard lastLogged[channel] != line else { return false }
        lastLogged[channel]=line; retries=0
        log(line+suffix)
        return true
    }
    /// "batch d:1a2b3c+d:4d5e6f" for the log.
    private func names(_ ids: [String]) -> String {
        let tokens=ids.compactMap{ id in store.batches.first{ $0.id == id }.map{ RestoreLog.d($0.displayToken) } }
        return tokens.isEmpty ? "no batch" : (tokens.count>1 ? "batches " : "batch ")+tokens.joined(separator:"+")
    }
    func check(reason: String) {
        prune(reason:"check")
        guard !store.batches.isEmpty else { return }
        guard Self.displayTokens().external != nil else { logOnce("check skipped: not exactly one external display",suffix:" (\(reason))"); return }
        if let b=env.blocked() { logOnce("check skipped: \(b.log)"); if b.log.hasPrefix("busy") { retryLater(reason) }; return }
        guard !evaluating else { log("check skipped (\(reason)): a check is already running"); return }
        guard store.batches.contains(where:{ !settled.contains($0.id) }) else { return }
        evaluating=true
        evaluate(allowDismissed:[]) { [weak self] stack,info,blockersFor in
            guard let self else { return }
            self.evaluating=false
            guard let stack else { self.logOnce("check skipped: \(info)"); return }
            // Batches left out of the stack: each reason logged once; a lasting one settles the batch for this arrival.
            let out=stack.leftOut.filter{ !stack.batchIDs.contains($0.key) }
            if !out.isEmpty {
                let text=out.sorted{ $0.key<$1.key }.map{ "\(self.names([$0.key])): \($0.value)" }.joined(separator:"; ")
                self.logOnce("left out: "+text,suffix:" (\(reason))",channel:"leftOut")
                for (id,skip) in out where !skip.transient { self.settled.insert(id) }
            }
            let mode=self.env.mode(), autoAllowed=self.restoreEndedAt != nil
            let recent=self.restoreEndedAt.map{ Date().timeIntervalSince($0)<=Self.switchWindow } ?? false
            let key=stack.batchIDs.sorted().joined(separator:",")
            switch LeftoverSpaces.step(stack,mode:mode,autoAllowed:autoAllowed,switchAllowed:recent && !self.switched.contains(key)) {
            case .offer(let plan): self.lastLogged["check"]=nil; self.ask(plan,info:info)
            case .remove(let plan): self.lastLogged["check"]=nil; self.autoRemove(plan,info:info)
            case .switchAway(let to): self.lastLogged["check"]=nil; self.switchAway(key:key,ids:stack.batchIDs,to:to,builtIn:LeftoverSpacesController.displayTokens().builtIn,info:info)
            case .skip(let skip):
                if self.offer != nil { self.clearOffer("\(skip)") }
                var line="\(self.names(stack.batchIDs)) not offered: \(skip)"
                if case .hasWindows(let positions)=skip {
                    let blockers=blockersFor(positions)
                    line+=" blockers=[\(LeftoverSpaces.blockersLog(blockers))]"
                    self.logOnce(line,suffix:" [\(info)] (\(reason))")
                    self.held(key:key,blockers)
                } else { self.logOnce(line,suffix:" [\(info)] (\(reason))") }
                if skip.transient { self.retryLater(reason) } else { for id in stack.batchIDs { self.settled.insert(id) } }
            }
        }
    }
    /// Reads Spaces on main, window occupancy off main (CGWindowList + AX), then plans every remembered batch on main.
    /// `stack` is nil when the displays or Spaces could not be read (`info` says why); `info` otherwise summarises what was read.
    private func evaluate(allowDismissed: Set<String>,_ done: @escaping (LeftoverStack?,String,_ blockers: ([Int]) -> [LeftoverSpaces.Blocker]) -> Void) {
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
                // busyDesktops: desktops (any display) holding at least one window; the blocking ones are listed separately.
                let info="busyDesktops=\(occupied.map{ "\($0.count)" } ?? "unreadable") minimizedUnknown=\(minimized.map(String.init) ?? "unreadable")"
                let stack=LeftoverSpaces.planStack(self.store.batches,spaces:spaces,builtInToken:builtIn,externalToken:t.external,occupied:occupied,
                                                   minimizedUnknown:minimized,bootTime:LeftoverSpaces.bootTime(),allowDismissed:allowDismissed)
                done(stack,info,{ LeftoverSpaces.blockers(positions:$0,spaces:spaces,builtInToken:builtIn,occupants:occupants ?? []) })
            }
        }
    }
    /// Held up by windows. If they are exactly windows the last restore failed to move, restore once more first (they
    /// belong on the external display); otherwise say once which desktop still has what.
    private func held(key: String,_ blockers: [LeftoverSpaces.Blocker]) {
        let tokens=Set(blockers.flatMap(\.tokens)), failed=env.failedTokens()
        if !tokens.isEmpty,tokens.isSubset(of:failed),!restoreRetried.contains(key) {
            restoreRetried.insert(key)
            if env.retryRestore() {
                log("blockers are windows the last restore put back: restored again, will check after")
                schedule(after:Self.checkDelay,reason:"after restore retry"); return
            }
            log("blockers are windows the last restore put back, but restore can't run now")
        }
        guard !blockedNotified.contains(key),!blockers.isEmpty else { return }
        blockedNotified.insert(key)
        log("told the user which desktop still has windows")
        var notice=UserNotice(title:LeftoverSpaces.blockedText(blockers),duration:8); notice.separate=true
        env.notify(notice)
    }
    /// The batches could be deleted, but the built-in display shows one of their desktops (the user stayed there after
    /// the restore). Switch to a built-in desktop outside them first, then check at once, so the prompt comes right away
    /// (auto mode: so they can be deleted). Once per group and arrival: if the user goes back, the usual
    /// "current desktop" skip applies.
    private func switchAway(key: String,ids: [String],to: UInt64,builtIn: String?,info: String) {
        switched.insert(key)
        guard let builtIn else { log("switch away skipped: no built-in display"); return }
        log("\(names(ids)) empty but the current built-in desktop is one of them: switching to desktop \(to) first [\(info)]")
        env.runner().switchTo(id:to,token:builtIn) { [weak self] result in
            guard let self else { return }
            self.log("switch away: \(result)")
            guard self.armed else { return }
            self.schedule(after:Self.switchSettle,reason:"after switch away")
        }
    }
    /// 自动删除: delete the whole stack without asking (`confirmed` re-checks everything first).
    private func autoRemove(_ plan: LeftoverPlan,info: String) {
        for id in plan.batchIDs { settled.insert(id) }
        log("auto-deleting \(names(plan.batchIDs)) desktops=\(plan.ids) [\(info)] (setting: auto)")
        confirmed(batchIDs:plan.batchIDs,via:"auto",auto:true)
    }
    static var detail: String { lk("在内置屏上，里面没有窗口。删掉后，那块屏再接上时会自动补回。") }
    /// 0.6.19: always its own notice 「内置屏还有 N 个空桌面」 with 删除; it no longer replaces or joins the restore result.
    private func ask(_ plan: LeftoverPlan,info: String) {
        let key=plan.key, ids=plan.batchIDs, n=plan.ids.count
        for id in ids { settled.insert(id) }
        if offer?.key != key || offer?.count != n { offer=(key,ids,n); offerLogged=false }
        defer { scheduleReminder(key) }
        if let last=lastAsked[key],Date().timeIntervalSince(last)<Self.reaskGap {
            log("\(names(ids)) still deletable, asked \(Int(Date().timeIntervalSince(last)))s ago: no new notice (menu item stays)"); return
        }
        lastAsked[key]=Date()
        let remove=UserNotice.Action(.removeLeftoverSpaces) { [weak self] in self?.confirmed(batchIDs:ids,via:"notification") }
        var notice=UserNotice(title:LeftoverSpaces.promptTitle(n),detail:Self.detail,actions:[remove],duration:0)
        notice.separate=true
        // Clicking the notification itself, or the menu item when banners are off, asks again in a dialog.
        notice.open={ [weak self] in self?.confirmWithAlert(batchIDs:ids,count:n) }
        notice.onUserDismiss={ [weak self] in self?.dismiss(batchIDs:ids) }
        log("asking about \(names(ids)) desktops=\(plan.ids) [\(info)]")
        env.notify(notice)
    }
    func dismiss(batchIDs: [String]) {
        let before=names(batchIDs)
        var changed=false
        for i in store.batches.indices where batchIDs.contains(store.batches[i].id) { store.batches[i].dismissed=true; changed=true }
        guard changed else { return }
        persist()
        if let o=offer,!Set(o.batchIDs).isDisjoint(with:batchIDs) { clearOffer("user closed the notice") }
        cancelReminder()
        log("user closed the notice: \(before) will not be asked again")
    }

    // MARK: menu item and reminder

    private func clearOffer(_ why: String) {
        guard let o=offer else { return }
        offer=nil; offerLogged=false
        log("menu item removed (\(o.count) desktops): \(why)")
    }
    private func offerStillValid(_ o: (key: String,batchIDs: [String],count: Int)) -> Bool {
        o.batchIDs.allSatisfy{ id in store.batches.contains{ $0.id == id && !$0.dismissed } }
    }
    /// Count for the menu item 「删除 N 个空桌面」, nil to hide it. Called each time the menu opens.
    func menuOffer() -> Int? {
        guard let o=offer,offerStillValid(o),
              Self.displayTokens().external != nil,Self.displayTokens().external == settledFor,env.blocked() == nil else { return nil }
        if !offerLogged { offerLogged=true; log("menu item shown: delete \(o.count) desktops") }
        return o.count
    }
    func menuClicked() {
        guard let o=offer else { log("menu item clicked but nothing to delete"); return }
        log("menu item clicked: delete \(o.count) desktops")
        confirmWithAlert(batchIDs:o.batchIDs,count:o.count)
    }
    private func cancelReminder() { reminderTimer?.invalidate(); reminderTimer=nil }
    /// One more prompt after `reminderDelay` when the desktops are still there and were not answered (once per arrival).
    private func scheduleReminder(_ key: String) {
        guard !reminded.contains(key),reminderTimer == nil else { return }
        let t=Timer(timeInterval:Self.reminderDelay,repeats:false) { [weak self] _ in
            guard let self else { return }
            self.reminderTimer=nil
            guard let o=self.offer,o.key == key,self.offerStillValid(o) else { return }
            self.reminded.insert(key)
            self.log("reminder: still not deleted after \(Int(Self.reminderDelay/60)) min, asking again")
            self.lastAsked[key]=nil; self.settled.subtract(o.batchIDs)
            self.check(reason:"reminder")
        }
        reminderTimer=t; RunLoop.main.add(t,forMode:.common)
    }
    private func confirmWithAlert(batchIDs: [String],count: Int) {
        let alert=NSAlert()
        alert.messageText=lk("删除内置屏上多出的 %@ 个空桌面？", "\(count)")
        alert.informativeText=Self.detail
        alert.addButton(withTitle:lk("删除")); alert.addButton(withTitle:lk("取消"))
        NSApp.activate(ignoringOtherApps:true)
        if alert.runModal() == .alertFirstButtonReturn { confirmed(batchIDs:batchIDs,via:"dialog") } else { log("dialog cancelled (desktops kept, may be asked at the next attach)") }
    }

    // MARK: deleting

    /// Developer test entry: one batch.
    func confirmed(batchID: String,via: String,completion: ((Bool) -> Void)?=nil) { confirmed(batchIDs:[batchID],via:via,completion:completion) }
    /// The user clicked 删除 (or `auto`: 自动删除 chose to). Everything is planned again; nothing is deleted when anything
    /// changed, including which batches would go together. An automatic delete that the re-check stops is only logged
    /// and checked again later, without a notice.
    func confirmed(batchIDs: [String],via: String,auto: Bool=false,completion: ((Bool) -> Void)?=nil) {
        log(auto ? "delete started (auto)" : "delete clicked (\(via))")
        func fail(_ log: String,_ user: String) {
            self.log("not deleted: \(log)")
            if auto { settled.subtract(batchIDs); retryLater("auto delete stopped") } else {
                var n=UserNotice(title:lk("没有删除：%@", user),duration:6); n.separate=true; env.notify(n)
            }
            completion?(false)
        }
        if let b=env.blocked() { return fail(b.log,b.user) }
        guard !batchIDs.isEmpty,batchIDs.allSatisfy({ id in store.batches.contains{ $0.id == id } }) else { return fail("batch no longer recorded",lk("桌面已变化")) }
        evaluate(allowDismissed:auto ? [] : Set(batchIDs)) { [weak self] stack,info,_ in
            guard let self else { return }
            guard let stack else { return fail("re-check failed (\(info))",lk("桌面已变化")) }
            let plan: LeftoverPlan
            switch stack.result {
            case .failure(let skip): return fail("\(skip) [\(info)]",skip.userText)
            case .success(let p): plan=p
            }
            guard Set(plan.batchIDs) == Set(batchIDs) else { return fail("the desktops to delete changed (\(self.names(plan.batchIDs)) instead of \(self.names(batchIDs)))",lk("桌面已变化")) }
            guard let builtIn=Self.displayTokens().builtIn else { return fail("no built-in display",lk("桌面已变化")) }
            if let b=self.env.blocked() { return fail(b.log,b.user) }
            let label=self.names(batchIDs)
            self.log("remove start \(label) ids=\(plan.ids) returnTo=\(plan.activeBuiltIn.map(String.init) ?? "-")")
            self.env.runner().remove(ids:plan.ids,token:builtIn,returnTo:plan.activeBuiltIn) { [weak self] result,back in
                guard let self else { return }
                switch result {
                case .success(let n):
                    self.log("removed \(n) of \(plan.ids.count) (\(label)); switch back: \(back)")
                    self.store.batches.removeAll{ batchIDs.contains($0.id) }; self.persist()
                    if self.offer?.key == plan.key { self.clearOffer("deleted") }; self.cancelReminder()
                    self.env.notify(self.removedNotice(n,auto:auto))
                    completion?(true)
                    // Batches that were stuck behind these may be at the end now.
                    if self.armed,!self.store.batches.isEmpty { self.settled=[]; self.retries=0; self.schedule(after:Self.checkDelay,reason:"after delete") }
                case .failure(let e):
                    self.log("remove failed (\(e.description.prefix(160))); switch back: \(back)")
                    // Never ask about a half-deleted batch again; the rest stays as it is.
                    for i in self.store.batches.indices where batchIDs.contains(self.store.batches[i].id) { self.store.batches[i].dismissed=true }
                    self.persist()
                    if self.offer?.key == plan.key { self.clearOffer("delete failed") }; self.cancelReminder()
                    self.prune(reason:"after failed remove")
                    var n=UserNotice(title:lk("没有删除：%@", e.description),duration:6); n.separate=true
                    self.env.notify(n)
                    completion?(false)
                }
            }
        }
    }
    /// 已删除 N 个空桌面. An automatic delete right after a restore is added to the restore notice instead of replacing it
    /// (its 撤销 / 查看 stay); otherwise it is its own notice next to the restore result.
    private func removedNotice(_ n: Int,auto: Bool) -> UserNotice {
        guard auto,let r=env.recentRestoreNotice() else { var notice=UserNotice(title:LeftoverSpaces.removedTitle(n),duration:4); notice.separate=true; return notice }
        var notice=r
        notice.title=LeftoverSpaces.removedJoinedTitle(restore:r.title,count:n)
        notice.restoreResult=false
        log("deleted notice added to the restore notice")
        return notice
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
            },
            recentRestoreNotice:{ [weak self] in self?.recentRestoreNotice() ?? nil },
            mode:{ [weak self] in self?.leftoverCleanup ?? .ask }))
    }
}
