// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

public enum MonitorRestorePlanner {
    public static func plan(record: MonitorLayoutRecord, monitor: MonitorIdentity, displayToken: String, snapshot: Snapshot, groupSpaces: [String:UInt64], allowCrossSpace: Bool = false) throws -> RestorePlan {
        try record.validate()
        guard record.monitor.key==monitor.key,
              snapshot.displays.filter({$0.role == .external}).count==1,
              snapshot.displays.contains(where:{$0.token==displayToken && $0.role == .external}) else { throw LayoutError.unsupported }
        let bindings=groupSpaces.map { DesktopBinding(label:$0.key,role:.external,spaceID:$0.value,snapshot:snapshot) }.filter { binding in
            snapshot.spaces.contains{$0.id==binding.spaceID && $0.kind == .ordinary && $0.displayToken==displayToken}
        }
        var plan=try Planner.plan(profile:record.profile,snapshot:snapshot,bindings:bindings,canMoveSpaces:true)
        let collapsed=Set(groupSpaces.values.filter { target in groupSpaces.values.filter{$0==target}.count>1 })
        for i in plan.entries.indices {
            if plan.entries[i].reason.contains(lk("多个窗口匹配")) {
                plan.entries[i].status = .skipped
                plan.entries[i].reason=lk("多个窗口匹配，已跳过；不会猜测应该调整哪一个")
            } else if let target=groupSpaces[plan.entries[i].saved.desktopLabel],collapsed.contains(target) {
                plan.entries[i].status = .blocked
                plan.entries[i].reason=lk("多个保存窗口组选择了同一桌面；桌面数量不足时不会合并布局")
            } else if plan.entries[i].status == .ready,let window=plan.entries[i].window,let target=plan.entries[i].targetSpace,window.spaceIDs != [target], !allowCrossSpace {
                plan.entries[i].status = .blocked
                plan.entries[i].reason=lk("需要跨桌面移动；请勾选「本次启用跨桌面恢复」（仅在已验证的系统版本可用）")
            }
        }
        return plan
    }
}
public enum JournalEntryState: String, Codable { case prepared, attempted, verified, unchanged, rolledBack, rollbackFailed, rollbackBlocked, blocked,
    /// A write was sent but the window is still exactly where it was before: nothing to undo.
    notMoved }
public struct RestoreJournalEntry: Codable {
    public var planIndex: Int
    public var before: ObservedWindow
    public var targetFrame: Rect
    public var targetDisplay: String
    public var targetSpace: UInt64? = nil
    public var sourceDisplay: String? = nil
    public var after: ObservedWindow?
    public var state: JournalEntryState
    public var detail: String
    public var tokenPinned: Bool? = nil
    /// 0.6.18: the check that failed (step, what differed, the reading), for the restore log.
    public var check: String? = nil
    /// 0.6.18: the window was tried a second time after it was put back.
    public var retried: Bool? = nil
}
public struct RestoreJournal: Codable {
    public var schemaVersion=1
    public var id: UUID
    public var createdAt: Date
    public var session: UUID
    public var topology: String
    public var entries: [RestoreJournalEntry]
    public var canUndo: Bool { entries.contains { [.verified,.rollbackFailed,.rollbackBlocked].contains($0.state) && $0.after != nil } }
    public func validate() throws {
        guard schemaVersion==1,!topology.isEmpty,!entries.isEmpty,
              Set(entries.map{$0.before.token}).count==entries.count,
              Set(entries.map(\.planIndex)).count==entries.count,
              entries.allSatisfy({$0.planIndex>=0 && !$0.before.token.isEmpty && $0.before.selector.usable && $0.before.frame.valid && $0.before.ordinary && !$0.before.fullScreen && !$0.before.minimized && $0.before.spaceIDs.count==1 && $0.targetFrame.valid && !$0.targetDisplay.isEmpty}) else { throw LayoutError.invalidProfile }
    }
}
/// One window that could not be restored, for the result notice (app + short reason, no window titles).
public struct RestoreFailure: Equatable {
    public enum Reason: String, Equatable { case notResponding, changed, failed }
    public var bundleID: String
    public var reason: Reason
    /// Where the window is now: 1-based desktop on its display, and whether that display is the built-in one.
    public var desktop: Int?
    public var onBuiltIn: Bool
    public init(bundleID: String,reason: Reason,desktop: Int? = nil,onBuiltIn: Bool = false) { self.bundleID=bundleID; self.reason=reason; self.desktop=desktop; self.onBuiltIn=onBuiltIn }
}
public struct ManualRestoreReport {
    public var journal: RestoreJournal?
    public var results: [RestoreResult]
    public var persistenceIssues: [String]
    public var failures: [RestoreFailure]=[]
    public init(journal: RestoreJournal?,results: [RestoreResult],persistenceIssues: [String],failures: [RestoreFailure] = []) {
        self.journal=journal; self.results=results; self.persistenceIssues=persistenceIssues; self.failures=failures
    }
}

// Cross-Space execution requires an explicitly supplied mover; default execution stays same-Space.
public enum ManualRestorer {
    private static func topology(_ journal: RestoreJournal,_ snapshot: Snapshot) -> Bool { journal.session==snapshot.session && journal.topology==snapshot.topology }
    private static func targetSpace(_ entry: RestoreJournalEntry) -> UInt64 { entry.targetSpace ?? entry.before.spaceIDs[0] }
    private static func sourceDisplay(_ entry: RestoreJournalEntry) -> String { entry.sourceDisplay ?? entry.targetDisplay }
    private static func validRoute(_ entry: RestoreJournalEntry,_ snapshot: Snapshot) -> Bool {
        snapshot.spaces.contains{$0.id==entry.before.spaceIDs[0] && $0.kind == .ordinary && $0.displayToken==sourceDisplay(entry)} &&
        snapshot.spaces.contains{$0.id==targetSpace(entry) && $0.kind == .ordinary && $0.displayToken==entry.targetDisplay} &&
        snapshot.displays.contains{$0.token==entry.targetDisplay} && snapshot.displays.contains{$0.token==sourceDisplay(entry)}
    }
    /// Why `current` is not (or not yet) the window `before` was. `hard`: another window or process, or (not pinned)
    /// another title/document; never waited on. Otherwise the app may still be settling (Electron and Chrome rebuild
    /// their Accessibility data right after a window changes display) and the window is read again.
    /// A pinned entry is identified by its runtime token (pid + CoreGraphics window number, both re-checked on every
    /// read) and process start time, so a title or document that reads differently for a moment does not fail it.
    static func identityProblem(_ current: ObservedWindow,_ before: ObservedWindow,_ snapshot: Snapshot,pinned: Bool) -> (reason: String,hard: Bool)? {
        if current.token != before.token || current.processStartedAt != before.processStartedAt || current.selector.bundleID != before.selector.bundleID { return ("another window or process",true) }
        if !pinned && current.selector != before.selector { return (current.selector.document != before.selector.document ? "document changed" : "title changed",true) }
        if current.fullScreen { return ("full screen",false) }
        if current.minimized { return ("minimized",false) }
        if !current.ordinary { return ("not read as an ordinary window (role, full-screen or minimized state unreadable)",false) }
        if !current.frame.valid { return ("frame unreadable",false) }
        if current.spaceIDs.count != 1 { return ("on \(current.spaceIDs.count) desktops",false) }
        let n=pinned ? snapshot.windows.filter{$0.token==before.token}.count : snapshot.windows.filter{before.selector.matches($0.selector)}.count
        if n != 1 { return (pinned ? "window not in this scan" : "\(n) windows match",false) }
        return nil
    }
    private static func identity(_ current: ObservedWindow,_ before: ObservedWindow,_ snapshot: Snapshot,pinned: Bool = false) -> Bool {
        identityProblem(current,before,snapshot,pinned:pinned) == nil
    }
    private static func inside(_ frame: Rect,_ bounds: Rect) -> Bool {
        frame.valid && bounds.valid && frame.x>=bounds.x-0.01 && frame.y>=bounds.y-0.01 && frame.x+frame.width<=bounds.x+bounds.width+0.01 && frame.y+frame.height<=bounds.y+bounds.height+0.01
    }
    /// Attempts per read when an app is slow to answer (see `TransientFailure`).
    public static let readAttempts=3
    static func retrying<T>(_ pause: () -> Void,_ body: () throws -> T) throws -> T {
        var attempt=1
        while true {
            do { return try body() }
            catch let error where isTransientFailure(error) && attempt<readAttempts { attempt += 1; pause(); pause() }
        }
    }
    /// Compact reading for the restore log: Spaces, frame and window state (never the title).
    public static func describe(_ w: ObservedWindow?) -> String {
        guard let w else { return "no reading" }
        let f=w.frame
        return "sp=\(w.spaceIDs) frame=(\(Int(f.x.rounded())),\(Int(f.y.rounded())) \(Int(f.width.rounded()))x\(Int(f.height.rounded()))) ordinary=\(w.ordinary) min=\(w.minimized) fs=\(w.fullScreen)"
    }
    /// One read of an executing window.
    enum Reading { case ok(ObservedWindow), differs(String,ObservedWindow), gone(String) }
    private static func read(_ entry: RestoreJournalEntry,_ journal: RestoreJournal,_ windows: WindowBackend,_ pause: () -> Void) throws -> Reading {
        let snapshot=try retrying(pause) { try windows.snapshot() }
        guard topology(journal,snapshot) else { return .gone("screens or desktops changed") }
        guard validRoute(entry,snapshot) else { return .gone("source or target desktop gone") }
        guard let current=try retrying(pause,{ try windows.readWindow(token:entry.before.token) }) else { return .gone("window closed or its process changed") }
        if let p=identityProblem(current,entry.before,snapshot,pinned:entry.tokenPinned==true) { return p.hard ? .gone(p.reason) : .differs(p.reason,current) }
        guard current.spaceIDs==entry.before.spaceIDs || current.spaceIDs==[targetSpace(entry)] else { return .differs("on desktop \(current.spaceIDs)",current) }
        return .ok(current)
    }
    /// A single read: the window when it is still the same window on its source or target desk, else nil.
    private static func live(_ entry: RestoreJournalEntry,_ journal: RestoreJournal,_ windows: WindowBackend,_ pause: () -> Void) throws -> ObservedWindow? {
        if case .ok(let w)=try read(entry,journal,windows,pause) { return w }
        return nil
    }
    /// Reads until `check` passes (returns nil), at most `polls` times. A window that is gone fails at once (it is never
    /// replaced by another one); a reading that only differs is read again. Throws a `RestoreCheckFailure` naming the step,
    /// what differed and the last reading. An app that stays silent still throws its transient error (not responding).
    private static func waitFor(_ step: String,_ entry: RestoreJournalEntry,_ journal: RestoreJournal,_ windows: WindowBackend,polls: Int,pause: () -> Void,_ check: (ObservedWindow) -> String?) throws -> ObservedWindow {
        var last="", seen: ObservedWindow?=nil
        let reads=max(polls,1)
        for attempt in 0..<reads {
            if attempt>0 { pause() }
            let r: Reading
            do { r=try read(entry,journal,windows,pause) }
            catch { if isTransientFailure(error) { throw error }; last="read failed (\(error))"; continue }
            switch r {
            case .gone(let why): throw RestoreCheckFailure(step,why,reading:describe(seen))
            case .differs(let why,let w): last=why; seen=w
            case .ok(let w):
                seen=w
                guard let why=check(w) else { return w }
                last=why
            }
        }
        throw RestoreCheckFailure(step,last.isEmpty ? "did not settle" : last,reading:describe(seen)+" after \(reads) reads")
    }
    /// Where a window is, for the failure notice: 1-based ordinary desktop on its display and whether that is the built-in one.
    static func location(of space: UInt64?,in snapshot: Snapshot?) -> (desktop: Int?,onBuiltIn: Bool) {
        guard let space,let snapshot,let s=snapshot.spaces.first(where:{ $0.id==space }) else { return (nil,false) }
        let ordered=snapshot.spaces.filter{ $0.displayToken==s.displayToken && $0.kind == .ordinary }
        let role=snapshot.displays.first{ $0.token==s.displayToken }?.role
        return (ordered.firstIndex{ $0.id==space }.map{ $0+1 },role == .builtIn)
    }
    /// Each window is independent: a window that fails is undone on its own and the rest still run. Only problems
    /// that make the whole session unsafe (journal not writable, screens or Spaces changed) stop the remaining windows.
    /// `deferredBundles`: apps that failed recently run last so they cannot hold up the others.
    /// `retryFailedMoves` (0.6.18): a window that was put back where it was (or never left) is tried once more after
    /// `retryPauses` pauses (about 1 s in the app), with every check made again from the start.
    public static func execute(_ plan: RestorePlan,windows: WindowBackend,spaces: SpacesBackend? = nil,approved: Bool,polls: Int = 5,pause: () -> Void = {},deferredBundles: Set<String> = [],retryFailedMoves: Bool = false,retryPauses: Int = 8,persist: (RestoreJournal) throws -> Void) -> ManualRestoreReport {
        var results=plan.entries.map{RestoreResult(title:$0.saved.selector.title,outcome:$0.status == .skipped ? .skipped : .blocked,detail:$0.reason)}
        func blockReady(_ detail: String) { for i in plan.entries.indices where plan.entries[i].status == .ready { results[i].detail=detail } }
        guard approved else { blockReady(lk("未确认此预览，没有执行写操作"));return ManualRestoreReport(journal:nil,results:results,persistenceIssues:[]) }
        var journal=RestoreJournal(id:UUID(),createdAt:Date(),session:plan.session,topology:plan.topology,entries:[])
        var issues=[String]()
        var failures=[RestoreFailure]()
        var start: Snapshot?
        do {
            let snapshot=try retrying(pause) { try windows.snapshot() };guard topology(journal,snapshot) else { throw LayoutError.readbackUnavailable }
            start=snapshot
            for i in plan.entries.indices where plan.entries[i].status == .ready {
                let planned=plan.entries[i]
                guard let before=planned.window,let frame=planned.targetFrame,let display=planned.targetDisplay,let target=planned.targetSpace,
                      before.spaceIDs.count==1,let source=snapshot.spaces.first(where:{$0.id==before.spaceIDs[0] && $0.kind == .ordinary}),
                      let bounds=snapshot.displays.first(where:{$0.token==display})?.visible,inside(frame,bounds) else {
                    results[i].detail=lk("预览过期，窗口、显示器或桌面无法可靠确认");continue
                }
                let read: ObservedWindow?
                do { read=try retrying(pause) { try windows.readWindow(token:before.token) } }
                catch {
                    // One slow or broken app must not block the other windows.
                    let slow=isTransientFailure(error)
                    results[i].detail=slow ? lk("应用没有响应，没有移动这个窗口") : lk("无法读取这个窗口，没有移动：%@", "\(error)")
                    let at=location(of:before.spaceIDs.first,in:snapshot)
                    failures.append(RestoreFailure(bundleID:before.selector.bundleID,reason:slow ? .notResponding : .failed,desktop:at.desktop,onBuiltIn:at.onBuiltIn));continue
                }
                guard let current=read,identity(current,before,snapshot,pinned:planned.tokenPinned==true),current.spaceIDs==before.spaceIDs,current.frame.near(before.frame,tolerance:0.01) else {
                    results[i].detail=lk("预览过期，窗口、显示器或桌面无法可靠确认");continue
                }
                guard before.spaceIDs==[target] || spaces?.canMove==true else { results[i].detail=lk("没有获准的跨桌面后端，未移动窗口");continue }
                let entry=RestoreJournalEntry(planIndex:i,before:current,targetFrame:frame,targetDisplay:display,targetSpace:target,sourceDisplay:source.displayToken,after:nil,state:.prepared,detail:lk("等待执行"),tokenPinned:planned.tokenPinned)
                guard validRoute(entry,snapshot) else { results[i].detail=lk("源或目标桌面已改变");continue }
                journal.entries.append(entry)
            }
            guard !journal.entries.isEmpty else { return ManualRestoreReport(journal:nil,results:results,persistenceIssues:[],failures:failures) }
            try journal.validate();try persist(journal)
        } catch { blockReady(lk("执行前快照无法保存或复核，没有移动窗口：%@", "\(error)"));return ManualRestoreReport(journal:nil,results:results,persistenceIssues:[lk("执行前快照：%@", "\(error)")]) }
        var stopAll=false, persistenceFailed=false
        var entryFailure=[Int:RestoreFailure.Reason]()
        func run(_ i: Int) {
            let entry=journal.entries[i];let target=targetSpace(entry);var writeInvoked=false
            let unmoved: (ObservedWindow) -> String? = { w in
                w.spaceIDs==entry.before.spaceIDs && w.frame.near(entry.before.frame,tolerance:0.01) ? nil : "window moved since the preview"
            }
            do {
                let initial=try waitFor("before restore",entry,journal,windows,polls:3,pause:pause,unmoved)
                if initial.spaceIDs==[target] && initial.frame.near(entry.targetFrame) {
                    journal.entries[i].after=initial;journal.entries[i].state = .unchanged;journal.entries[i].detail=lk("已在目标位置和桌面，没有写入窗口");try persist(journal);entryFailure[i]=nil;return
                }
                journal.entries[i].state = .attempted;journal.entries[i].detail=lk("已保存快照与写入意图")
                do { try persist(journal) } catch { journal.entries[i].state = .blocked;journal.entries[i].detail=lk("写前日志失败，没有写入此窗口：%@", "\(error)");issues.append(journal.entries[i].detail);stopAll=true;persistenceFailed=true;return }
                var current=try waitFor("before move",entry,journal,windows,polls:3,pause:pause,unmoved)
                if current.spaceIDs != [target] {
                    guard let spaces,spaces.canMove else { throw LayoutError.unsupported }
                    writeInvoked=true;try spaces.move(window:current,to:target)
                    let moved=try waitFor("after move",entry,journal,windows,polls:polls,pause:pause) { w in w.spaceIDs==[target] ? nil : "still on desktop \(w.spaceIDs)" }
                    current=moved;journal.entries[i].after=moved;journal.entries[i].detail=lk("目标普通桌面已回读，准备调整几何");try persist(journal)
                }
                if !current.frame.near(entry.targetFrame) {
                    journal.entries[i].after=current;try persist(journal)
                    // An app may still adjust a window that just changed display: write only after two equal readings.
                    var previous: Rect?=nil
                    let atWrite=try waitFor("before resize",entry,journal,windows,polls:max(polls,2),pause:pause) { w in
                        guard w.spaceIDs==[target] else { return "left desktop \(target): \(w.spaceIDs)" }
                        if let p=previous,w.frame.near(p,tolerance:0.5) { return nil }
                        previous=w.frame
                        return "frame still changing"
                    }
                    if !atWrite.frame.near(current.frame,tolerance:0.01) { journal.entries[i].after=atWrite;try persist(journal) }
                    if !atWrite.frame.near(entry.targetFrame) { writeInvoked=true;try windows.setFrame(window:atWrite,to:entry.targetFrame) }
                }
                let actual=try waitFor("after resize",entry,journal,windows,polls:polls,pause:pause) { w in
                    w.spaceIDs != [target] ? "left desktop \(target): \(w.spaceIDs)" : (w.frame.near(entry.targetFrame) ? nil : "frame not at the target")
                }
                journal.entries[i].after=actual;journal.entries[i].state = .verified;journal.entries[i].detail=lk("目标普通桌面、位置和大小均已回读验证");entryFailure[i]=nil;try persist(journal)
            } catch {
                let slow=isTransientFailure(error)
                let check=error as? RestoreCheckFailure
                let why=slow ? lk("应用没有响应") : (check != nil ? lk("窗口读数没对上") : "\(error)")
                journal.entries[i].check=check?.description ?? (slow ? "app did not answer" : "\(error)")
                if writeInvoked {
                    let now=try? live(entry,journal,windows,pause)
                    journal.entries[i].after=now ?? journal.entries[i].after
                    if let now,now.spaceIDs==entry.before.spaceIDs,now.frame.near(entry.before.frame,tolerance:0.01) {
                        journal.entries[i].state = .notMoved;journal.entries[i].detail=lk("未移动：%@", why)
                    } else {
                        journal.entries[i].state = .attempted;journal.entries[i].detail=lk("恢复未通过验证：%@", why)
                        rollback(&journal,only:[i],windows:windows,spaces:spaces,polls:polls,pause:pause,persist:persist,issues:&issues)
                    }
                } else { journal.entries[i].state = .blocked;journal.entries[i].detail=slow ? lk("应用没有响应，没有移动这个窗口") : lk("写入前窗口或桌面改变，没有写入此窗口") }
                entryFailure[i]=slow ? .notResponding : (writeInvoked ? .failed : .changed)
                do { try persist(journal) } catch { issues.append(lk("最终日志更新失败：%@", "\(error)")); stopAll=true; persistenceFailed=true }
                // Screens or Spaces changed under us: nothing else can be trusted this run.
                if let now=try? retrying(pause,{ try windows.snapshot() }),!topology(journal,now) { stopAll=true }
            }
        }
        let order=journal.entries.indices.filter{ !deferredBundles.contains(journal.entries[$0].before.selector.bundleID) }+journal.entries.indices.filter{ deferredBundles.contains(journal.entries[$0].before.selector.bundleID) }
        for i in order {
            if stopAll { journal.entries[i].state = .blocked;journal.entries[i].detail=lk("屏幕、桌面或日志出现问题，已停止后续恢复");continue }
            run(i)
        }
        // A window that is back where it started (rolled back or never moved) gets one more try a moment later.
        if retryFailedMoves && !stopAll && !persistenceFailed {
            let again=order.filter{ [.rolledBack,.notMoved].contains(journal.entries[$0].state) }
            if !again.isEmpty {
                for _ in 0..<max(retryPauses,0) { pause() }
                for i in again where !stopAll {
                    let first=journal.entries[i].check
                    journal.entries[i].retried=true;journal.entries[i].check=nil;journal.entries[i].state = .prepared
                    run(i)
                    let second=journal.entries[i].state == .verified || journal.entries[i].state == .unchanged ? "ok" : (journal.entries[i].check ?? "-")
                    journal.entries[i].check="try 1: \(first ?? "-"); try 2: \(second)"
                    if journal.entries[i].state == .verified { journal.entries[i].detail=lk("目标普通桌面、位置和大小均已回读验证")+lk("（第二次成功）") }
                    do { try persist(journal) } catch { issues.append(lk("最终日志更新失败：%@", "\(error)")); persistenceFailed=true }
                }
            }
        }
        if persistenceFailed { rollback(&journal,windows:windows,spaces:spaces,polls:polls,pause:pause,persist:persist,issues:&issues) }
        do { try persist(journal) } catch { issues.append(lk("最终日志更新失败：%@", "\(error)")) }
        for i in order {
            guard let reason=entryFailure[i] else { continue }
            let e=journal.entries[i]
            let at=location(of:(e.after ?? e.before).spaceIDs.first,in:start)
            failures.append(RestoreFailure(bundleID:e.before.selector.bundleID,reason:reason,desktop:at.desktop,onBuiltIn:at.onBuiltIn))
        }
        for entry in journal.entries {
            let outcome: Outcome = [.verified,.unchanged].contains(entry.state) ? .verified : (entry.state == .blocked ? .blocked : .failed)
            results[entry.planIndex]=RestoreResult(title:results[entry.planIndex].title,outcome:outcome,detail:entry.detail,observed:entry.after)
        }
        return ManualRestoreReport(journal:journal,results:results,persistenceIssues:issues,failures:failures)
    }
    /// The last thing we saw of this window is exactly its starting point: it never moved.
    private static func neverMoved(_ entry: RestoreJournalEntry) -> Bool {
        guard let after=entry.after else { return false }
        return after.spaceIDs==entry.before.spaceIDs && after.frame.near(entry.before.frame,tolerance:0.01)
    }
    private static func rollback(_ journal: inout RestoreJournal,only: Set<Int>? = nil,windows: WindowBackend,spaces: SpacesBackend?,polls: Int,pause: () -> Void,persist: (RestoreJournal) throws -> Void,issues: inout [String]) {
        for i in journal.entries.indices.reversed() where (only?.contains(i) ?? true) && [.attempted,.verified,.rollbackFailed,.rollbackBlocked].contains(journal.entries[i].state) {
            let entry=journal.entries[i];var writeInvoked=false
            do {
                guard let after=entry.after else { journal.entries[i].state = .rollbackBlocked;journal.entries[i].detail=lk("无法安全撤销：身份、桌面或位置改变，或缺少写后回读");continue }
                let asLeft: (ObservedWindow) -> String? = { w in w.spaceIDs==after.spaceIDs && w.frame.near(after.frame,tolerance:0.01) ? nil : "changed since the restore" }
                var current: ObservedWindow
                do { current=try waitFor("before undo",entry,journal,windows,polls:3,pause:pause,asLeft) }
                catch let e as RestoreCheckFailure { journal.entries[i].state = .rollbackBlocked;journal.entries[i].detail=lk("无法安全撤销：身份、桌面或位置改变，或缺少写后回读");journal.entries[i].check=[entry.check,"undo: \(e)"].compactMap{ $0 }.joined(separator:"; ");continue }
                if current.spaceIDs != entry.before.spaceIDs {
                    guard let spaces,spaces.canMove else { journal.entries[i].state = .rollbackBlocked;journal.entries[i].detail=lk("跨桌面撤销未获准，没有派发");continue }
                    try persist(journal)
                    guard let atWrite=try live(entry,journal,windows,pause),atWrite.spaceIDs==current.spaceIDs,atWrite.frame.near(current.frame,tolerance:0.01) else { journal.entries[i].state = .rollbackBlocked;journal.entries[i].detail=lk("撤销前窗口改变，保留后续调整");continue }
                    writeInvoked=true;try spaces.move(window:atWrite,to:entry.before.spaceIDs[0])
                    let returned=try waitFor("undo move",entry,journal,windows,polls:polls,pause:pause) { w in w.spaceIDs==entry.before.spaceIDs ? nil : "still on desktop \(w.spaceIDs)" }
                    current=returned;journal.entries[i].after=returned;try persist(journal)
                }
                if !current.frame.near(entry.before.frame,tolerance:0.01) {
                    try persist(journal)
                    guard let atWrite=try live(entry,journal,windows,pause),atWrite.spaceIDs==entry.before.spaceIDs,atWrite.frame.near(current.frame,tolerance:0.01) else { journal.entries[i].state = .rollbackBlocked;journal.entries[i].detail=lk("撤销前窗口改变，保留后续调整");continue }
                    writeInvoked=true;try windows.setFrame(window:atWrite,to:entry.before.frame)
                }
                let restored=try waitFor("undo resize",entry,journal,windows,polls:polls,pause:pause) { w in
                    w.spaceIDs==entry.before.spaceIDs && w.frame.near(entry.before.frame) ? nil : "not back at the original place"
                }
                journal.entries[i].after=restored;journal.entries[i].state = .rolledBack;journal.entries[i].detail=lk("已回滚到原普通桌面、位置和大小。%@", "\(entry.detail)")
            } catch {
                if writeInvoked { journal.entries[i].after=(try? live(entry,journal,windows,pause)) ?? journal.entries[i].after }
                else if neverMoved(entry) {
                    // Could not read the window back, but the last reading shows it never left its place: nothing to undo.
                    journal.entries[i].state = .notMoved;journal.entries[i].detail=lk("未移动：%@", isTransientFailure(error) ? lk("应用没有响应") : "\(error)")
                    do { try persist(journal) } catch { issues.append(lk("回滚日志更新失败：%@", "\(error)")) }
                    continue
                }
                journal.entries[i].state = .rollbackFailed;journal.entries[i].detail=lk("回滚失败：%@；请检查实际窗口，可显式重试撤销", "\(error)")
            }
            do { try persist(journal) } catch { issues.append(lk("回滚日志更新失败：%@", "\(error)")) }
        }
    }
    public static func undo(_ original: RestoreJournal,windows: WindowBackend,spaces: SpacesBackend? = nil,approved: Bool,polls: Int = 5,pause: () -> Void = {},persist: (RestoreJournal) throws -> Void) -> ManualRestoreReport {
        var journal=original;var issues=[String]()
        guard approved else { return ManualRestoreReport(journal:journal,results:journal.entries.map{RestoreResult(title:$0.before.selector.title,outcome:.blocked,detail:lk("未确认撤销，没有写入窗口"))},persistenceIssues:[]) }
        do { try journal.validate();try persist(journal) } catch { return ManualRestoreReport(journal:journal,results:journal.entries.map{RestoreResult(title:$0.before.selector.title,outcome:.blocked,detail:lk("撤销前日志失败：%@", "\(error)"))},persistenceIssues:[lk("撤销前日志：%@", "\(error)")]) }
        let eligible=Set(journal.entries.indices.filter{[.verified,.rollbackFailed,.rollbackBlocked].contains(journal.entries[$0].state)})
        rollback(&journal,windows:windows,spaces:spaces,polls:polls,pause:pause,persist:persist,issues:&issues)
        do { try persist(journal) } catch { issues.append(lk("撤销最终日志更新失败：%@", "\(error)")) }
        let results=journal.entries.enumerated().map { index,entry in
            let outcome: Outcome = !eligible.contains(index) ? .skipped : (entry.state == .rolledBack ? .verified : (entry.state == .rollbackBlocked ? .blocked : .failed))
            return RestoreResult(title:entry.before.selector.title,outcome:outcome,detail:eligible.contains(index) ? entry.detail : lk("此窗口无需撤销"),observed:entry.after)
        }
        return ManualRestoreReport(journal:journal,results:results,persistenceIssues:issues)
    }
}
public enum RestoreJournalStore {
    private static func encoded(_ journal: RestoreJournal) throws -> Data {
        try journal.validate(); let encoder=JSONEncoder(); encoder.outputFormatting=[.prettyPrinted,.sortedKeys]; return try encoder.encode(journal)
    }
    public static func create(_ journal: RestoreJournal,in directory: URL) throws -> URL {
        let data=try encoded(journal)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let url=directory.appendingPathComponent("restore-\(journal.id.uuidString).json")
        try data.write(to:url,options:.withoutOverwriting)
        _=try load(from:url); return url
    }
    public static func update(_ journal: RestoreJournal,at url: URL) throws {
        let original=try load(from:url)
        guard original.id==journal.id,original.session==journal.session,original.topology==journal.topology,
              original.entries.map(\.before)==journal.entries.map(\.before),original.entries.map(\.targetFrame)==journal.entries.map(\.targetFrame),original.entries.map(\.targetDisplay)==journal.entries.map(\.targetDisplay),original.entries.map(\.targetSpace)==journal.entries.map(\.targetSpace),original.entries.map(\.sourceDisplay)==journal.entries.map(\.sourceDisplay) else { throw LayoutError.invalidProfile }
        try encoded(journal).write(to:url,options:.atomic)
        _=try load(from:url)
    }
    public static func load(from url: URL) throws -> RestoreJournal {
        let journal=try JSONDecoder().decode(RestoreJournal.self,from:Data(contentsOf:url)); try journal.validate(); return journal
    }
}
