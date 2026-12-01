// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 0.6.18: desktops a monitor left on the built-in display.
///
/// When an external monitor goes away, macOS moves its desktops to the built-in display and gives them back when the
/// same monitor returns. With two different monitors (office / home) the other monitor's desktops stay on the built-in
/// display, and after a shared-mode restore they are empty. LayoutKeeper remembers each such batch and, once another
/// monitor is attached and restored, asks once whether to delete it (`LeftoverCleanup.ask`, the default) or, when the
/// user chose 自动删除 (`LeftoverCleanup.auto`), deletes it without asking. Only whole, empty batches are ever deleted.
///
/// A batch is deleted whole or not at all: deleting only some of a monitor's desktops would renumber the rest when that
/// monitor returns, and the saved layout refers to desktops by position. With the whole batch gone the monitor comes back
/// with one fresh desktop and the usual auto-add + restore puts everything in place.
/// This is separate from the hidden unplug-time removal (`AutoSpaces.removeAvailable`), which stays forced off.
public struct LeftoverSpaceRef: Codable, Equatable, Sendable {
    public var id: UInt64
    /// Survives logouts and restarts (ids are reused); nil when macOS did not report one.
    public var uuid: String?
    public init(id: UInt64,uuid: String?) { self.id=id; self.uuid=uuid }
}

public struct LeftoverBatch: Codable, Equatable, Sendable {
    public var id: String
    /// Runtime UUID of the monitor that left these desktops (not a serial number).
    public var displayToken: String
    public var unpluggedAt: Date
    /// In the order they sit on the built-in display.
    public var spaces: [LeftoverSpaceRef]
    /// `LeftoverSpaces.bootTime()` when recorded; ids are only trusted within the same boot.
    public var bootTime: Double
    /// The user closed the notice for this batch: never ask about it again.
    public var dismissed: Bool
    public init(id: String=UUID().uuidString,displayToken: String,unpluggedAt: Date,spaces: [LeftoverSpaceRef],bootTime: Double,dismissed: Bool=false) {
        self.id=id; self.displayToken=displayToken; self.unpluggedAt=unpluggedAt; self.spaces=spaces; self.bootTime=bootTime; self.dismissed=dismissed
    }
}

public struct LeftoverStore: Codable, Equatable, Sendable {
    public var version=1
    public var batches: [LeftoverBatch]=[]
    public init(batches: [LeftoverBatch]=[]) { self.batches=batches }
}

/// 设置 → 布局 → 「多出的空桌面」: what to do with a deletable batch once another monitor was attached and restored.
public enum LeftoverCleanup: String, CaseIterable, Codable, Sendable {
    /// 先问我 (default): a notice with 删除, plus the menu item.
    case ask
    /// 自动删除: the whole batch is deleted without asking, then a short notice says so.
    case auto
    public static let preferenceKey="leftoverCleanup"
    public static let defaultValue: LeftoverCleanup = .ask
    /// The stored value; anything missing or unknown is `ask`.
    public static func stored(_ raw: String?) -> LeftoverCleanup { raw.flatMap(LeftoverCleanup.init(rawValue:)) ?? defaultValue }
    public var title: String {
        switch self {
        case .ask: return lk("先问我")
        case .auto: return lk("自动删除")
        }
    }
}

/// What the controller does with one batch after `LeftoverSpaces.plan`.
public enum LeftoverStep: Equatable, Sendable {
    /// Show the 删除 notice / menu item.
    case offer(LeftoverPlan)
    /// Delete the whole batch now (auto mode).
    case remove(LeftoverPlan)
    /// The built-in display's current desktop is one of the batch and everything else allows deleting: make `to` (a
    /// built-in desktop outside the batch) current first, then check again.
    case switchAway(to: UInt64)
    case skip(LeftoverSkip)
}

/// Why a batch is not offered (or not deleted). `description` is for the restore log, `userText` for a notice.
public enum LeftoverSkip: Error, Equatable, CustomStringConvertible, Sendable {
    case sameDisplay, dismissed, fullScreen, changed, notAtEnd, wouldLeaveNone, tooMany(Int)
    case occupancyUnknown, hasWindows([Int]), minimizedUnknown(Int?), active(Int)
    public var description: String {
        switch self {
        case .sameDisplay: return "same monitor is attached (macOS gives these desktops back)"
        case .dismissed: return "user closed the notice for this batch"
        case .fullScreen: return "a full-screen or split-view Space is open"
        case .changed: return "desktops changed since the unplug"
        case .notAtEnd: return "not at the end of the built-in display (the user moved or added desktops)"
        case .wouldLeaveNone: return "the built-in display would have no desktop left"
        case .tooMany(let n): return "\(n) desktops, over the per-run limit"
        case .occupancyUnknown: return "window locations unreadable"
        case .hasWindows(let p): return "desktop \(p.map(String.init).joined(separator:",")) on the built-in display has windows"
        case .minimizedUnknown(let n): return n.map{ "\($0) minimized window(s) without a known desktop" } ?? "minimized windows unreadable"
        case .active(let p): return "desktop \(p) on the built-in display is the current one"
        }
    }
    /// Worth checking again a little later in the same attach (the user may close a window or switch desktops).
    public var transient: Bool {
        switch self {
        case .fullScreen,.occupancyUnknown,.hasWindows,.minimizedUnknown,.active: return true
        default: return false
        }
    }
    public var userText: String {
        switch self {
        case .fullScreen: return AutoSpaces.Blocker.fullScreenActive.description
        case .hasWindows: return lk("桌面里有窗口，不删")
        case .active: return lk("要删的桌面正在使用")
        case .occupancyUnknown,.minimizedUnknown: return lk("读不到窗口所在桌面")
        default: return lk("桌面已变化")
        }
    }
}

public struct LeftoverPlan: Equatable, Sendable {
    /// The batch at the end of the built-in display (first of `batchIDs`).
    public var batchID: String
    /// Built-in Space ids to delete, in display order.
    public var ids: [UInt64]
    /// The built-in display's current desktop before deleting, to return to afterwards.
    public var activeBuiltIn: UInt64?
    /// 0.6.19: every batch deleted together (stacked at the end of the built-in display), end of the display first.
    public var batchIDs: [String]
    public init(batchID: String,ids: [UInt64],activeBuiltIn: UInt64?,batchIDs: [String]?=nil) {
        self.batchID=batchID; self.ids=ids; self.activeBuiltIn=activeBuiltIn; self.batchIDs=batchIDs ?? [batchID]
    }
    /// Identifies the group for the menu item, the reminder and re-asking.
    public var key: String { batchIDs.sorted().joined(separator:",") }
}

/// 0.6.19: batches stacked at the end of the built-in display (the newest unplug's desktops behind the older ones, nothing
/// in between) are planned and deleted together, so an older batch is no longer stuck behind a newer one.
public struct LeftoverStack: Equatable, Sendable {
    /// What to do with the stacked batches (`batchIDs`). On failure `batchIDs` names the batches the reason is about.
    public var result: Result<LeftoverPlan,LeftoverSkip>
    /// End of the display first; empty when no batch could be stacked at the end.
    public var batchIDs: [String]
    /// Batches left out of the plan and why (logged; a lasting reason settles them for this arrival).
    public var leftOut: [String:LeftoverSkip]
    /// The built-in desktop to make current before deleting: the last one that belongs to no remembered batch.
    public var switchTarget: UInt64?
}

public enum LeftoverSpaces {
    public static let maxBatches=3
    public static let fileName="leftover-spaces.json"

    /// Seconds since 1970 of the last boot (kern.boottime); 0 when unreadable.
    public static func bootTime() -> Double {
        var tv=timeval(); var size=MemoryLayout<timeval>.stride
        var mib: [Int32]=[CTL_KERN,KERN_BOOTTIME]
        guard sysctl(&mib,2,&tv,&size,nil,0)==0 else { return 0 }
        return Double(tv.tv_sec)+Double(tv.tv_usec)/1_000_000
    }
    static func sameBoot(_ a: Double,_ b: Double) -> Bool { a>0 && b>0 && abs(a-b)<2 }

    /// The batch an unplug produced: ordinary built-in Spaces that were on the external display just before.
    public static func makeBatch(before: SpaceCensus,after spaces: [Space],builtInToken: String,displayToken: String,at date: Date,bootTime: Double) -> LeftoverBatch? {
        let was=Set(before.external), own=Set(before.builtIn)
        let moved=spaces.filter{ $0.displayToken==builtInToken && $0.kind == .ordinary && was.contains($0.id) && !own.contains($0.id) }
        guard !moved.isEmpty else { return nil }
        return LeftoverBatch(displayToken:displayToken,unpluggedAt:date,spaces:moved.map{ LeftoverSpaceRef(id:$0.id,uuid:$0.uuid) },bootTime:bootTime)
    }
    /// Adds a batch: replaces an older batch of the same monitor, keeps at most `maxBatches` (newest).
    public static func record(_ batch: LeftoverBatch,in store: LeftoverStore) -> LeftoverStore {
        var s=store
        let mine=Set(batch.spaces.map(\.id))
        s.batches.removeAll{ $0.displayToken==batch.displayToken }
        for i in s.batches.indices where s.batches[i].bootTime==batch.bootTime { s.batches[i].spaces.removeAll{ mine.contains($0.id) } }
        s.batches.removeAll{ $0.spaces.isEmpty }
        s.batches.append(batch)
        if s.batches.count>maxBatches { s.batches.removeFirst(s.batches.count-maxBatches) }
        return s
    }
    /// Where a remembered desktop is now: by uuid when known, else by id within the same boot only.
    public static func resolve(_ ref: LeftoverSpaceRef,batchBoot: Double,in spaces: [Space],bootTime: Double) -> Space? {
        if let u=ref.uuid { return spaces.first{ $0.uuid==u } }
        guard sameBoot(batchBoot,bootTime) else { return nil }
        return spaces.first{ $0.id==ref.id }
    }
    /// Keeps the store in step with the system: a batch whose desktops are back on an external display was reclaimed by
    /// its monitor (dropped); desktops that no longer exist were deleted outside LayoutKeeper (dropped one by one).
    /// Ids are refreshed from uuids after a restart. Returns the new store and one log note per change.
    public static func prune(_ store: LeftoverStore,spaces: [Space],builtInToken: String,bootTime: Double) -> (store: LeftoverStore,notes: [String]) {
        var out=LeftoverStore(), notes=[String]()
        out.version=store.version
        for var b in store.batches {
            let tag="batch \(RestoreLog.d(b.displayToken))"
            if !sameBoot(b.bootTime,bootTime) && b.spaces.contains(where:{ $0.uuid == nil }) { notes.append("\(tag) dropped: restarted and desktops have no uuid"); continue }
            var kept=[LeftoverSpaceRef](), reclaimed=false, gone=0
            for ref in b.spaces {
                guard let s=resolve(ref,batchBoot:b.bootTime,in:spaces,bootTime:bootTime) else { gone+=1; continue }
                if s.displayToken != builtInToken { reclaimed=true; break }
                kept.append(LeftoverSpaceRef(id:s.id,uuid:ref.uuid ?? s.uuid))
            }
            if reclaimed { notes.append("\(tag) reclaimed: its desktops are on an external display again"); continue }
            if gone>0 { notes.append("\(tag): \(gone) gone (deleted outside LayoutKeeper)") }
            if kept.isEmpty { notes.append("\(tag) dropped: no desktop left"); continue }
            if kept != b.spaces { b.spaces=kept }
            b.bootTime=kept.allSatisfy{ $0.uuid != nil } ? bootTime : b.bootTime
            out.batches.append(b)
        }
        return (out,notes)
    }
    /// Whether `batch` may be offered for deletion now, on its own. All of it or nothing (see the type comment).
    /// `occupied`: Spaces holding a window (nil = unreadable). `minimizedUnknown`: minimized windows whose desktop is unknown (nil = unreadable).
    public static func plan(_ batch: LeftoverBatch,spaces: [Space],builtInToken: String,externalToken: String?,occupied: Set<UInt64>?,minimizedUnknown: Int?,bootTime: Double,ignoreDismissed: Bool=false) -> Result<LeftoverPlan,LeftoverSkip> {
        planStack([batch],spaces:spaces,builtInToken:builtInToken,externalToken:externalToken,occupied:occupied,minimizedUnknown:minimizedUnknown,bootTime:bootTime,allowDismissed:ignoreDismissed ? [batch.id] : []).result
    }
    /// 0.6.19: plans every remembered batch at once. Batches whose desktops sit at the end of the built-in display, one
    /// behind the other with nothing in between, form a stack that is deleted in one go. Each batch is still deleted
    /// whole or not at all: from the end, whole batches are taken until one has a window (it and everything in front of
    /// it stay), the built-in display would be left with no desktop, or the per-run limit is reached.
    /// `allowDismissed`: batches the user closed the notice for that may still be planned (an explicit 删除 click).
    public static func planStack(_ batches: [LeftoverBatch],spaces: [Space],builtInToken: String,externalToken: String?,occupied: Set<UInt64>?,minimizedUnknown: Int?,bootTime: Double,allowDismissed: Set<String>=[]) -> LeftoverStack {
        var leftOut=[String:LeftoverSkip]()
        let builtIn=spaces.filter{ $0.displayToken==builtInToken && $0.kind == .ordinary }
        let order=builtIn.map(\.id)
        var candidates=[(batch: LeftoverBatch,ids: [UInt64])](), recorded=Set<UInt64>()
        for b in batches {
            let ids=b.spaces.compactMap{ resolve($0,batchBoot:b.bootTime,in:spaces,bootTime:bootTime) }.filter{ $0.displayToken==builtInToken && $0.kind == .ordinary }.map(\.id)
            recorded.formUnion(ids)
            if b.dismissed && !allowDismissed.contains(b.id) { leftOut[b.id] = .dismissed; continue }
            if let externalToken,externalToken.caseInsensitiveCompare(b.displayToken) == .orderedSame { leftOut[b.id] = .sameDisplay; continue }
            guard ids.count==b.spaces.count,!ids.isEmpty,Set(ids).count==ids.count else { leftOut[b.id] = .changed; continue }
            candidates.append((b,ids))
        }
        func none(_ fallback: LeftoverSkip) -> LeftoverStack {
            LeftoverStack(result:.failure(batches.last.flatMap{ leftOut[$0.id] } ?? fallback),batchIDs:[],leftOut:leftOut,switchTarget:nil)
        }
        if AutoSpaces.fullScreenActive(spaces) {
            for c in candidates { leftOut[c.batch.id] = .fullScreen }
            return LeftoverStack(result:.failure(.fullScreen),batchIDs:candidates.map(\.batch.id),leftOut:leftOut,switchTarget:nil)
        }
        // Stack from the end of the built-in display: a batch whose desktops are exactly the last ones, then the batch
        // exactly in front of it, and so on.
        var end=order.count, stack=[(batch: LeftoverBatch,ids: [UInt64])]()
        var rest=candidates
        while let i=rest.firstIndex(where:{ c in c.ids.count<=end && Set(order[(end-c.ids.count)..<end])==Set(c.ids) }) {
            let c=rest.remove(at:i); stack.append(c); end-=c.ids.count
        }
        for c in rest { leftOut[c.batch.id] = .notAtEnd }
        // The built-in display keeps at least one desktop: the front-most batches stay if needed.
        while end==0,let front=stack.popLast() { leftOut[front.batch.id] = .wouldLeaveNone; end+=front.ids.count }
        guard !stack.isEmpty else { return none(.changed) }
        func position(_ id: UInt64) -> Int { (order.firstIndex(of:id) ?? 0)+1 }
        func fail(_ skip: LeftoverSkip) -> LeftoverStack {
            for c in stack where leftOut[c.batch.id] == nil { leftOut[c.batch.id]=skip }
            return LeftoverStack(result:.failure(skip),batchIDs:stack.map(\.batch.id),leftOut:leftOut,switchTarget:nil)
        }
        guard let occupied else { return fail(.occupancyUnknown) }
        // Windows: whole batches from the end until one holds a window; that one and the ones in front of it stay.
        if let k=stack.firstIndex(where:{ $0.ids.contains(where:occupied.contains) }) {
            let busy=order.filter{ stack[k].ids.contains($0) && occupied.contains($0) }.map(position)
            if k==0 { return fail(.hasWindows(busy)) }
            for c in stack[k...] { leftOut[c.batch.id] = .hasWindows(busy) }
            stack=Array(stack[..<k])
        }
        // Per-run limit, whole batches from the end.
        var total=0, keep=0
        for c in stack { guard total+c.ids.count<=AutoSpaces.maxPerRun else { break }; total+=c.ids.count; keep+=1 }
        if keep==0 { return fail(.tooMany(stack[0].ids.count)) }
        for c in stack[keep...] { leftOut[c.batch.id] = .tooMany(total+c.ids.count) }
        stack=Array(stack[..<keep])
        guard let minimizedUnknown else { return fail(.minimizedUnknown(nil)) }
        guard minimizedUnknown==0 else { return fail(.minimizedUnknown(minimizedUnknown)) }
        let ids=Set(stack.flatMap(\.ids))
        let target=order.last{ !recorded.contains($0) && !ids.contains($0) }
        if let id=builtIn.first(where:{ $0.active && ids.contains($0.id) })?.id {
            var r=fail(.active(position(id))); r.switchTarget=target; return r
        }
        let batchIDs=stack.map(\.batch.id)
        return LeftoverStack(result:.success(LeftoverPlan(batchID:batchIDs[0],ids:order.filter{ ids.contains($0) },activeBuiltIn:builtIn.first(where:\.active)?.id,batchIDs:batchIDs)),
                             batchIDs:batchIDs,leftOut:leftOut,switchTarget:target)
    }
    /// Decides what to do with the planned stack. `autoAllowed`: this check belongs to an arrival whose attach session
    /// (restore included) has ended; otherwise auto mode only offers. `switchAllowed`: moving the user off a leftover
    /// desktop is still welcome (shortly after the attach, at most once per group and arrival).
    public static func step(_ stack: LeftoverStack,mode: LeftoverCleanup,autoAllowed: Bool,switchAllowed: Bool) -> LeftoverStep {
        switch stack.result {
        case .success(let p): return mode == .auto && autoAllowed ? .remove(p) : .offer(p)
        case .failure(.active(let position)):
            // `planStack` reports `active` only after every other check passed (all its desktops empty, at the end).
            guard switchAllowed,let to=stack.switchTarget else { return .skip(.active(position)) }
            return .switchAway(to:to)
        case .failure(let skip): return .skip(skip)
        }
    }
    /// The restore result notice with the automatic delete added: "已恢复 5 个窗口 · 已删除 4 个空桌面".
    public static func removedJoinedTitle(restore: String,count: Int) -> String { restore+lk(" · 已删除 %@ 个空桌面", "\(count)") }
    public static func removedTitle(_ count: Int) -> String { lk("已删除 %@ 个空桌面", "\(count)") }
    /// 0.6.18: who keeps a leftover desktop busy. `position`: 1-based desktop on the built-in display (as in `hasWindows`).
    public struct Blocker: Equatable, Sendable {
        public var position: Int
        public var apps: [String]
        public var tokens: [String]
        public init(position: Int,apps: [String],tokens: [String]) { self.position=position; self.apps=apps; self.tokens=tokens }
    }
    /// One window seen on a Space: runtime token ("pid:windowID") and app name (never a window title).
    public struct Occupant: Equatable, Sendable {
        public var space: UInt64
        public var token: String
        public var app: String
        public init(space: UInt64,token: String,app: String) { self.space=space; self.token=token; self.app=app }
    }
    public static func blockers(positions: [Int],spaces: [Space],builtInToken: String,occupants: [Occupant]) -> [Blocker] {
        let order=spaces.filter{ $0.displayToken==builtInToken && $0.kind == .ordinary }.map(\.id)
        return positions.compactMap { p -> Blocker? in
            guard p>=1,p<=order.count else { return nil }
            let here=occupants.filter{ $0.space==order[p-1] }
            var apps=[String](); for o in here where !apps.contains(o.app) { apps.append(o.app) }
            return Blocker(position:p,apps:apps,tokens:here.map(\.token).sorted())
        }
    }
    /// "第 6 个桌面还有 Antigravity，移走后可删除"
    public static func blockedText(_ blockers: [Blocker]) -> String {
        let positions=blockers.map{ String($0.position) }.joined(separator:lk("、"))
        var apps=[String](); for b in blockers { for a in b.apps where !apps.contains(a) { apps.append(a) } }
        let names=apps.isEmpty ? lk("窗口") : apps.prefix(3).joined(separator:lk("、"))+(apps.count>3 ? lk("等") : "")
        return lk("第 %@ 个桌面还有 %@，移走后可删除", positions, names)
    }
    /// 0.6.19: rechecks of held-up batches back off: 1 minute, 5 minutes, then every 15 minutes.
    public static let retryIntervals: [TimeInterval]=[60,300,900]
    /// Delay before recheck number `attempt` (0-based) in a row that found nothing new.
    public static func retryDelay(attempt: Int) -> TimeInterval { retryIntervals[max(0,min(attempt,retryIntervals.count-1))] }
    /// 0.6.19: the delete prompt is its own notice (no longer added to the restore result): "内置屏还有 4 个空桌面".
    public static func promptTitle(_ count: Int) -> String { lk("内置屏还有 %@ 个空桌面", "\(count)") }
    /// For the restore log: "6: com.app 123:456, …".
    public static func blockersLog(_ blockers: [Blocker]) -> String {
        blockers.map{ "\($0.position): \($0.apps.joined(separator:"+")) \($0.tokens.joined(separator:","))" }.joined(separator:"; ")
    }
    public static func load(from url: URL) -> LeftoverStore {
        guard let data=try? Data(contentsOf:url) else { return LeftoverStore() }
        let d=JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let s=try? d.decode(LeftoverStore.self,from:data),s.version==1 else { return LeftoverStore() }
        return s
    }
    public static func save(_ store: LeftoverStore,to url: URL) throws {
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        let e=JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting=[.prettyPrinted,.sortedKeys]
        try e.encode(store).write(to:url,options:.atomic)
    }
}
