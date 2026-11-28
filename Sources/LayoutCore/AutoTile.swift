// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 「自动整理」: keep one screen's current desktop laid out with the 「整理当前屏幕」 grid as windows come and go.
/// Off for every screen until the user turns it on for that screen.
public struct AutoTileSettings: Codable, Equatable {
    public static let preferenceKey="autoTile"
    /// DisplayRef strings of the screens it is on for.
    public var screens: [String]=[]
    /// Bundle IDs that are never moved.
    public var excludedApps: [String]=[]
    public init(screens: [String] = [],excludedApps: [String] = []) { self.screens=screens; self.excludedApps=excludedApps }
    enum CodingKeys: String, CodingKey { case screens, excludedApps }
    public init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        screens=try c.decodeIfPresent([String].self,forKey:.screens) ?? []
        excludedApps=try c.decodeIfPresent([String].self,forKey:.excludedApps) ?? []
    }
    /// Nothing is watched or moved while this is false.
    public var anyOn: Bool { !screens.isEmpty }
    public func isOn(_ ref: String) -> Bool { screens.contains(ref) }
    public mutating func set(_ ref: String,on: Bool) {
        screens.removeAll{ $0==ref }
        if on { screens.append(ref); screens.sort() }
    }
    public func excludes(_ bundleID: String) -> Bool { excludedApps.contains(bundleID) }
    public mutating func exclude(_ bundleID: String) {
        guard !bundleID.isEmpty,!excludes(bundleID) else { return }
        excludedApps.append(bundleID); excludedApps.sort()
    }
    public mutating func include(_ bundleID: String) { excludedApps.removeAll{ $0==bundleID } }
}

public enum AutoTilePlanner {
    public struct Placement: Equatable {
        public var token: String
        public var frame: Rect
        public init(token: String,frame: Rect) { self.token=token; self.frame=frame }
    }
    public enum Outcome: Equatable {
        case nothing
        /// The cells would be smaller than 「整理当前屏幕」 allows: nothing moves.
        case tooMany(count: Int)
        /// Every window with its cell, in order (the first is the big cell when there are three).
        case layout([Placement])
    }
    /// Windows a pass looks at: the 「整理当前屏幕」 candidates minus excluded apps and windows that would not move or resize.
    public static func candidates(_ windows: [ObservedWindow],activeSpace: UInt64,settings: AutoTileSettings,skipped: Set<String>) -> [ObservedWindow] {
        TidyLayout.candidates(windows,activeSpace:activeSpace).filter{ !settings.excludes($0.selector.bundleID) && !skipped.contains($0.token) }
    }
    /// Keeps the order stable: windows already known keep their place, gone ones drop out, new ones go to the end
    /// (left to right). With nothing known yet, the order is the one that moves windows least.
    public static func updatedOrder(_ order: [String],windows: [ObservedWindow],area: Rect) -> [String] {
        let present=Set(windows.map(\.token))
        let kept=order.filter{ present.contains($0) }
        let known=Set(kept)
        let fresh=windows.filter{ !known.contains($0.token) }.sorted{ ($0.frame.x,$0.frame.y,$0.token)<($1.frame.x,$1.frame.y,$1.token) }
        if kept.isEmpty,let slots=TidyLayout.slots(count:windows.count,in:area) {
            let pairs=TidyLayout.assign(windows,to:slots)
            let index=Dictionary(uniqueKeysWithValues:slots.enumerated().map{ ($0.element,$0.offset) })
            let sorted=pairs.sorted{ (index[$0.slot] ?? 0)<(index[$1.slot] ?? 0) }
            if sorted.count==windows.count { return sorted.map(\.window.token) }
        }
        return kept+fresh.map(\.token)
    }
    public static func plan(order: [String],windows: [ObservedWindow],area: Rect) -> Outcome {
        let byToken=Dictionary(windows.map{ ($0.token,$0) },uniquingKeysWith:{ a,_ in a })
        let ordered=order.filter{ byToken[$0] != nil }
        guard !ordered.isEmpty else { return .nothing }
        guard let slots=TidyLayout.slots(count:ordered.count,in:area) else { return .tooMany(count:ordered.count) }
        return .layout(zip(ordered,slots).map{ Placement(token:$0.0,frame:$0.1) })
    }
    /// Placements whose window is not there already (within `tolerance`): the only windows a pass touches.
    public static func moves(_ placements: [Placement],windows: [ObservedWindow],tolerance: Double = PlacementTolerance.value) -> [Placement] {
        let byToken=Dictionary(windows.map{ ($0.token,$0.frame) },uniquingKeysWith:{ a,_ in a })
        return placements.filter{ p in byToken[p.token].map{ !$0.near(p.frame,tolerance:tolerance) } ?? false }
    }
    /// 「与下一个窗口互换位置」. The last one swaps with the first.
    public static func swapWithNext(_ order: [String],token: String) -> [String]? {
        guard order.count>1,let i=order.firstIndex(of:token) else { return nil }
        var o=order; o.swapAt(i,(i+1)%o.count); return o
    }
    /// 「把当前窗口设为大窗口」: it goes to the first cell, the others keep their order.
    public static func promote(_ order: [String],token: String) -> [String]? {
        guard let i=order.firstIndex(of:token),i>0 else { return nil }
        var o=order; o.remove(at:i); o.insert(token,at:0); return o
    }
    /// A window the user let go of. Dropped with its centre on another window's cell: the two swap.
    /// Anywhere else it simply goes back to its cell (nil = order unchanged).
    public static func drop(_ order: [String],token: String,frame: Rect,placements: [Placement]) -> [String]? {
        guard let i=order.firstIndex(of:token) else { return nil }
        let cx=frame.x+frame.width/2, cy=frame.y+frame.height/2
        guard let target=placements.first(where:{ $0.token != token && cx>=$0.frame.x && cx<$0.frame.x+$0.frame.width && cy>=$0.frame.y && cy<$0.frame.y+$0.frame.height }),
              let j=order.firstIndex(of:target.token) else { return nil }
        var o=order; o.swapAt(i,j); return o
    }
}

public enum PlacementTolerance { public static let value: Double=6 }

/// When a pass may run. Every reason here pauses it; the pass runs once more when the reason is gone.
public enum AutoTileGate {
    public struct Conditions: Equatable {
        public var settingsOn=false
        public var userPaused=false
        public var trusted=true
        public var locked=false
        public var asleep=false
        /// Restoring on connect, a resolution switch, a scene, reopen restore, 「整理当前屏幕」, a display change…
        public var otherFeature: String?
        public init() {}
    }
    public static func pauseReason(_ c: Conditions) -> String? {
        if !c.settingsOn { return "off" }
        if c.userPaused { return "paused" }
        if !c.trusted { return "no permission" }
        if c.locked { return "screen locked" }
        if c.asleep { return "asleep" }
        return c.otherFeature
    }
    /// Screens a pass tiles: on in settings, connected, told apart reliably, and not held after a screen went away.
    public static func screens(_ settings: AutoTileSettings,connected: [(ref: String,ambiguous: Bool)],held: Bool) -> [String] {
        guard settings.anyOn,!held else { return [] }
        return connected.filter{ !$0.ambiguous && settings.isOn($0.ref) }.map(\.ref)
    }
}

/// A screen went away: nothing is tiled (so its windows are not squeezed onto the screens left) until as many
/// screens are back and restoring on connect is done, or the user resumes by hand.
public struct AutoTileHold: Equatable {
    public private(set) var held=false
    private var last: Int?
    private var needed=0
    public init() {}
    public mutating func update(screenCount: Int,attachRunning: Bool) {
        defer { last=screenCount }
        if let last,screenCount<last { held=true; needed=max(needed,last); return }
        if held,screenCount>=needed,!attachRunning { held=false; needed=0 }
    }
    public mutating func release() { held=false; needed=0 }
}

/// The 「自动整理」 submenu.
public struct AutoTileMenu: Equatable {
    public struct Screen: Equatable {
        public var name: String
        public var on: Bool
        /// Why it can't be turned on (same-model monitors told apart only by UUID); nil when it can.
        public var blocked: String?
        public init(name: String,on: Bool,blocked: String? = nil) { self.name=name; self.on=on; self.blocked=blocked }
    }
    public var screens: [Screen]
    public var paused: Bool
    public var hotkeys: HotkeySettings
    public init(screens: [Screen],paused: Bool,hotkeys: HotkeySettings = .defaults) { self.screens=screens; self.paused=paused; self.hotkeys=hotkeys }
    public static let screenPrefix="autoTile-screen-"
    public static let pauseID="autoTile-pause"
    public static let settingsID="autoTile-settings"
    public var anyOn: Bool { screens.contains{ $0.on } }
    public var item: MenuItemModel {
        var children=screens.enumerated().map { i,s in
            MenuItemModel(kind:.action,id:Self.screenPrefix+"\(i)",title:s.name,enabled:s.blocked == nil,reason:s.blocked,checked:s.on)
        }
        children.append(.separator("autoTile-sep"))
        if anyOn {
            children.append(MenuItemModel(kind:.action,id:Self.pauseID,title:paused ? lk("继续自动整理") : lk("暂停自动整理"),hotkey:hotkeys.shown(.autoTilePause)))
        }
        children.append(MenuItemModel(kind:.action,id:Self.settingsID,title:lk("自动整理设置…")))
        return MenuItemModel(kind:.submenu,id:"autoTile",title:paused && anyOn ? lk("自动整理（已暂停）") : lk("自动整理"),symbol:"rectangle.split.2x2",children:children)
    }
}
