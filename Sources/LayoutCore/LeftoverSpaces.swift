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
    public var batchID: String
    /// Built-in Space ids to delete, in display order.
    public var ids: [UInt64]
    /// The built-in display's current desktop before deleting, to return to afterwards.
    public var activeBuiltIn: UInt64?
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
    /// Whether `batch` may be offered for deletion now. All of it or nothing (see the type comment).
    /// `occupied`: Spaces holding a window (nil = unreadable). `minimizedUnknown`: minimized windows whose desktop is unknown (nil = unreadable).
    public static func plan(_ batch: LeftoverBatch,spaces: [Space],builtInToken: String,externalToken: String?,occupied: Set<UInt64>?,minimizedUnknown: Int?,bootTime: Double,ignoreDismissed: Bool=false) -> Result<LeftoverPlan,LeftoverSkip> {
        if batch.dismissed && !ignoreDismissed { return .failure(.dismissed) }
        if let externalToken,externalToken.caseInsensitiveCompare(batch.displayToken) == .orderedSame { return .failure(.sameDisplay) }
        if AutoSpaces.fullScreenActive(spaces) { return .failure(.fullScreen) }
        var ids=[UInt64]()
        for ref in batch.spaces {
            guard let s=resolve(ref,batchBoot:batch.bootTime,in:spaces,bootTime:bootTime),s.displayToken==builtInToken,s.kind == .ordinary else { return .failure(.changed) }
            ids.append(s.id)
        }
        guard !ids.isEmpty,Set(ids).count==ids.count else { return .failure(.changed) }
        let builtIn=spaces.filter{ $0.displayToken==builtInToken && $0.kind == .ordinary }
        let order=builtIn.map(\.id)
        guard order.count>ids.count else { return .failure(.wouldLeaveNone) }
        guard Set(order.suffix(ids.count))==Set(ids) else { return .failure(.notAtEnd) }
        guard ids.count<=AutoSpaces.maxPerRun else { return .failure(.tooMany(ids.count)) }
        guard let occupied else { return .failure(.occupancyUnknown) }
        let busy=order.enumerated().filter{ ids.contains($0.element) && occupied.contains($0.element) }.map{ $0.offset+1 }
        guard busy.isEmpty else { return .failure(.hasWindows(busy)) }
        guard let minimizedUnknown else { return .failure(.minimizedUnknown(nil)) }
        guard minimizedUnknown==0 else { return .failure(.minimizedUnknown(minimizedUnknown)) }
        if let i=order.firstIndex(where:{ id in ids.contains(id) && builtIn.first{ $0.id==id }?.active == true }) { return .failure(.active(i+1)) }
        let sorted=order.filter{ ids.contains($0) }
        return .success(LeftoverPlan(batchID:batch.id,ids:sorted,activeBuiltIn:builtIn.first(where:\.active)?.id))
    }
    /// Decides what to do with a planned batch. `autoAllowed`: this check belongs to an arrival whose attach session
    /// (restore included) has ended; otherwise auto mode only offers. `switchAllowed`: moving the user off a leftover
    /// desktop is still welcome (shortly after the attach, at most once per batch and arrival).
    public static func step(_ planned: Result<LeftoverPlan,LeftoverSkip>,batch: LeftoverBatch,mode: LeftoverCleanup,autoAllowed: Bool,switchAllowed: Bool,spaces: [Space],builtInToken: String,bootTime: Double) -> LeftoverStep {
        switch planned {
        case .success(let p): return mode == .auto && autoAllowed ? .remove(p) : .offer(p)
        case .failure(.active(let position)):
            // `plan` reports `active` only after every other check passed (all desktops of the batch empty, at the end).
            guard switchAllowed,let to=switchTarget(batch,spaces:spaces,builtInToken:builtInToken,bootTime:bootTime) else { return .skip(.active(position)) }
            return .switchAway(to:to)
        case .failure(let skip): return .skip(skip)
        }
    }
    /// The built-in desktop to switch to before deleting `batch`: the nearest one in front of the batch (the last
    /// ordinary built-in desktop that is not part of it). nil when there is none.
    public static func switchTarget(_ batch: LeftoverBatch,spaces: [Space],builtInToken: String,bootTime: Double) -> UInt64? {
        let mine=Set(batch.spaces.compactMap{ resolve($0,batchBoot:batch.bootTime,in:spaces,bootTime:bootTime)?.id })
        guard !mine.isEmpty else { return nil }
        return spaces.last{ $0.displayToken==builtInToken && $0.kind == .ordinary && !mine.contains($0.id) }?.id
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
    /// A restore result notice with the delete prompt added: "已恢复 5 个窗口 · 内置屏还有 4 个空桌面".
    public static func joinedTitle(restore: String,count: Int) -> String { restore+lk(" · 内置屏还有 %@ 个空桌面", "\(count)") }
    /// Buttons of the joined notice: 删除 first, except after a failed restore where 重试 stays first.
    public static func joinedActions(_ restore: [NoticeAction]) -> [NoticeAction] {
        let rest=restore.filter{ $0 != .removeLeftoverSpaces }
        return rest.first == .retry ? rest+[.removeLeftoverSpaces] : [.removeLeftoverSpaces]+rest
    }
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
