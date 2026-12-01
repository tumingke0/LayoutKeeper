// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 0.6.19 分辨率: one saved resolution per external monitor, switched by hand from the menu bar (no automatic switch yet).
/// Public CoreGraphics display modes only; nothing here talks to the monitor itself (no DDC).

/// What a display mode looks like to the user. The macOS mode number is not stored: it can change after a reboot or with
/// another cable, so a saved resolution is matched by its sizes and refresh rate instead.
public struct ResolutionSpec: Codable, Equatable, Hashable, Sendable {
    /// Size in points (what the desktop "looks like").
    public var pointWidth: Int
    public var pointHeight: Int
    /// Size in pixels sent to the monitor (twice the points for HiDPI modes).
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Whole hertz; 0 when macOS does not report one.
    public var refreshRate: Int
    public init(pointWidth: Int,pointHeight: Int,pixelWidth: Int,pixelHeight: Int,refreshRate: Int) {
        self.pointWidth=pointWidth; self.pointHeight=pointHeight; self.pixelWidth=pixelWidth; self.pixelHeight=pixelHeight; self.refreshRate=refreshRate
    }
    public var hiDPI: Bool { pixelWidth>pointWidth }
    /// Rates closer than this count as the same (59.94 and 60 Hz are both "60").
    public static let refreshTolerance=1
    /// Same sizes; same rate unless either side does not know its rate.
    public func sameMode(as o: ResolutionSpec) -> Bool {
        guard pointWidth==o.pointWidth,pointHeight==o.pointHeight,pixelWidth==o.pixelWidth,pixelHeight==o.pixelHeight else { return false }
        return refreshRate==0 || o.refreshRate==0 || abs(refreshRate-o.refreshRate)<=Self.refreshTolerance
    }
    /// "2560×1440（HiDPI）· 60 Hz"
    public var label: String {
        var s="\(pointWidth)×\(pointHeight)"
        if hiDPI { s+=lk("（HiDPI）") }
        if refreshRate>0 { s+=" · \(refreshRate) Hz" }
        return s
    }
    /// Log form, no localisation: "2560x1440 px5120x2880 60Hz hidpi".
    public var logText: String { "\(pointWidth)x\(pointHeight) px\(pixelWidth)x\(pixelHeight) \(refreshRate)Hz\(hiDPI ? " hidpi" : "")" }
}

/// One entry of a display's public mode list.
public struct LiveMode: Equatable, Sendable {
    /// macOS mode number (valid for this connection only).
    public var id: Int32
    public var spec: ResolutionSpec
    /// macOS says the desktop can run in it (the others are for games and video).
    public var usable: Bool
    public init(id: Int32,spec: ResolutionSpec,usable: Bool = true) { self.id=id; self.spec=spec; self.usable=usable }
}

public enum ResolutionIssue: Error, Equatable {
    case notConnected, noSaved, notFound, mirrored, asleep, ambiguous
    public var code: String {
        switch self {
        case .notConnected: return "not-connected"; case .noSaved: return "no-saved"; case .notFound: return "mode-not-offered"
        case .mirrored: return "mirrored"; case .asleep: return "asleep"; case .ambiguous: return "same-model-twins"
        }
    }
    public var message: String {
        switch self {
        case .notConnected: return lk("这块屏幕已断开")
        case .noSaved: return lk("还没有保存过分辨率")
        case .notFound: return lk("这块屏现在不支持保存的分辨率，没有改动")
        case .mirrored: return lk("镜像显示时不能切换")
        case .asleep: return lk("屏幕在睡眠")
        case .ambiguous: return lk("有两块同型号的屏，暂时分不清")
        }
    }
}

public enum ResolutionMatcher {
    /// The mode to switch to for a saved resolution: same sizes and rate, usable for the desktop. Never "the closest":
    /// a resolution the user never chose is not switched to.
    public static func match(_ saved: ResolutionSpec,in modes: [LiveMode]) -> Result<LiveMode,ResolutionIssue> {
        let same=modes.filter{ $0.usable && $0.spec.sameMode(as:saved) }
        guard !same.isEmpty else { return .failure(.notFound) }
        // Prefer the exact rate when several modes only differ by a fraction of a hertz.
        return .success(same.first{ $0.spec.refreshRate==saved.refreshRate } ?? same[0])
    }
    /// Why this display can't be saved or switched now (nil = it can).
    public static func blocked(mirrored: Bool,asleep: Bool,twins: Bool) -> ResolutionIssue? {
        if twins { return .ambiguous }
        if mirrored { return .mirrored }
        if asleep { return .asleep }
        return nil
    }
    /// Keys shared by two or more connected displays (same model without a readable serial): they can't be told apart
    /// yet, so their resolution is neither saved nor switched.
    public static func twinKeys(_ keys: [String]) -> Set<String> {
        Set(Dictionary(keys.map{ ($0,1) },uniquingKeysWith:+).filter{ $0.value>1 }.keys)
    }
}

public struct SavedResolution: Codable, Equatable, Sendable {
    public var spec: ResolutionSpec
    /// The monitor's name when it was saved (for Settings later; not used to match).
    public var name: String
    public var savedAt: Date
    public init(spec: ResolutionSpec,name: String,savedAt: Date) { self.spec=spec; self.name=name; self.savedAt=savedAt }
}

/// What to do with a monitor's saved resolution when it is connected (0.6.20). Default: nothing.
public enum ResolutionPolicy: String, Codable, CaseIterable, Sendable {
    case off, ask, auto
    public static let defaultPolicy=ResolutionPolicy.off
    public var title: String {
        switch self { case .off: return lk("不处理"); case .ask: return lk("先问我"); case .auto: return lk("自动") }
    }
}

/// Saved resolutions keyed by the monitor key (`LiveDisplay.key`, the same "monitor-vendor-model-serial" as layouts).
public struct ResolutionProfile: Codable, Equatable, Sendable {
    public static let currentSchema=1
    public var schemaVersion: Int
    public var entries: [String:SavedResolution]
    /// Per monitor key; a key without an entry is `ResolutionPolicy.defaultPolicy`. Added in 0.6.20 (older files have none).
    public var policy: [String:ResolutionPolicy]
    public init(entries: [String:SavedResolution] = [:],policy: [String:ResolutionPolicy] = [:]) {
        self.schemaVersion=Self.currentSchema; self.entries=entries; self.policy=policy
    }
    public init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        schemaVersion=try c.decodeIfPresent(Int.self,forKey:.schemaVersion) ?? Self.currentSchema
        entries=try c.decodeIfPresent([String:SavedResolution].self,forKey:.entries) ?? [:]
        policy=try c.decodeIfPresent([String:ResolutionPolicy].self,forKey:.policy) ?? [:]
    }
    public func policy(for key: String) -> ResolutionPolicy { policy[key] ?? .defaultPolicy }
    public mutating func setPolicy(_ p: ResolutionPolicy,for key: String) {
        if p == .defaultPolicy { policy[key]=nil } else { policy[key]=p }
    }
    /// Another app changed the resolution back after an automatic switch: never retry; ask next time instead.
    /// Returns true when the policy was changed.
    @discardableResult public mutating func downgradeAfterRevert(key: String) -> Bool {
        guard policy(for:key) == .auto else { return false }
        policy[key] = .ask; return true
    }
}

/// What happens to one monitor's saved resolution when it is connected, before the windows are restored.
public enum ResolutionConnect {
    public enum Skip: Equatable {
        case policyOff, noSaved, alreadyThere, notOffered
        case blocked(ResolutionIssue)
        /// BetterDisplay, MonitorControl or Lunar is running: automatic switching is skipped (they may change it back).
        case thirdParty([String])
        public var code: String {
            switch self {
            case .policyOff: return "policy-off"; case .noSaved: return "no-saved"; case .alreadyThere: return "already-there"
            case .notOffered: return "mode-not-offered"; case .blocked(let i): return "blocked-\(i.code)"
            case .thirdParty(let n): return "third-party-\(n.joined(separator:"+"))"
            }
        }
    }
    public enum Decision: Equatable {
        case skip(Skip)
        /// Switch now (app-only preview, check, then permanent).
        case auto(LiveMode)
        /// Offer it in a notification; windows are restored meanwhile.
        case ask(LiveMode)
    }
    public static func decide(policy: ResolutionPolicy,saved: ResolutionSpec?,current: ResolutionSpec?,modes: [LiveMode],
                              blocked: ResolutionIssue?,conflicts: [String]) -> Decision {
        guard policy != .off else { return .skip(.policyOff) }
        if let blocked { return .skip(.blocked(blocked)) }
        guard let saved else { return .skip(.noSaved) }
        if let current,current.sameMode(as:saved) { return .skip(.alreadyThere) }
        guard case .success(let mode)=ResolutionMatcher.match(saved,in:modes) else { return .skip(.notOffered) }
        if policy == .auto { return conflicts.isEmpty ? .auto(mode) : .skip(.thirdParty(conflicts)) }
        return .ask(mode)
    }
}

/// Screen events caused by LayoutKeeper's own resolution switch are not a plug-in, wake or unplug (same idea as
/// `SelfArrangementGuard`): covered while the switch is in progress or awaiting 保留 / 还原, and `grace` seconds after.
public struct SelfModeGuard: Equatable, Sendable {
    public static let grace: TimeInterval=8
    public private(set) var displays: Set<UInt32>?
    public private(set) var until: Date?
    public private(set) var inProgress=false
    public private(set) var label=""
    public init() {}
    public mutating func begin(displays ids: Set<UInt32>,label l: String) { displays=ids; inProgress=true; until=nil; label=l }
    public mutating func end(at now: Date) { guard inProgress else { return }; inProgress=false; until=now+Self.grace }
    public func covers(_ current: Set<UInt32>,at now: Date) -> Bool {
        guard let displays,current==displays else { return false }
        return inProgress || (until.map{ now<$0 } ?? false)
    }
}

/// The 「分辨率」 submenu. External monitors only; nil hides it (no external monitor).
public struct ResolutionMenu: Equatable {
    public struct Display: Equatable {
        public var id: UInt32
        public var name: String
        public var current: ResolutionSpec?
        public var saved: ResolutionSpec?
        public var blocked: ResolutionIssue?
        public init(id: UInt32,name: String,current: ResolutionSpec?,saved: ResolutionSpec?,blocked: ResolutionIssue? = nil) {
            self.id=id; self.name=name; self.current=current; self.saved=saved; self.blocked=blocked
        }
    }
    public var displays: [Display]
    /// Something blocks every switch (a confirmation is open, windows are being restored…).
    public var busy: String?
    /// Running display utilities that may change the resolution back (BetterDisplay, MonitorControl, Lunar).
    public var conflicts: [String]
    public init(displays: [Display],busy: String? = nil,conflicts: [String] = []) { self.displays=displays; self.busy=busy; self.conflicts=conflicts }

    public static let prefix="res."
    public static let savePrefix="res.save."
    public static let applyPrefix="res.apply."
    public enum Action: Equatable { case save(UInt32), apply(UInt32) }
    public static func parse(_ id: String) -> Action? {
        if id.hasPrefix(savePrefix),let d=UInt32(id.dropFirst(savePrefix.count)) { return .save(d) }
        if id.hasPrefix(applyPrefix),let d=UInt32(id.dropFirst(applyPrefix.count)) { return .apply(d) }
        return nil
    }
    public static func conflictHint(_ names: [String]) -> String? {
        names.isEmpty ? nil : lk("%@ 正在运行，建议在它里面设置分辨率", names.joined(separator:"、"))
    }

    func items(_ d: Display,showName: Bool) -> [MenuItemModel] {
        var out=[MenuItemModel]()
        if showName { out.append(MenuItemModel(kind:.status,id:"res.name.\(d.id)",title:d.name,enabled:false)) }
        out.append(MenuItemModel(kind:.status,id:"res.now.\(d.id)",title:lk("当前：%@", d.current?.label ?? lk("读不到")),enabled:false))
        let saveWhy=busy ?? d.blocked?.message ?? (d.current == nil ? lk("读不到当前分辨率") : nil)
        out.append(MenuItemModel(kind:.action,id:Self.savePrefix+"\(d.id)",title:lk("保存当前分辨率"),symbol:"square.and.arrow.down",enabled:saveWhy == nil,reason:saveWhy))
        var applyWhy=busy ?? d.blocked?.message
        if applyWhy == nil {
            if let s=d.saved { if let c=d.current,c.sameMode(as:s) { applyWhy=lk("已经是 %@", s.label) } }
            else { applyWhy=ResolutionIssue.noSaved.message }
        }
        let applyReason=applyWhy ?? d.saved.map{ lk("保存的是 %@", $0.label) }
        out.append(MenuItemModel(kind:.action,id:Self.applyPrefix+"\(d.id)",title:lk("切换到已保存的分辨率"),symbol:"arrow.uturn.backward.circle",enabled:applyWhy == nil,reason:applyReason))
        return out
    }
    public var menuItem: MenuItemModel {
        var children=[MenuItemModel]()
        if let hint=Self.conflictHint(conflicts) { children.append(MenuItemModel(kind:.status,id:"res.conflict",title:hint,symbol:"exclamationmark.triangle",enabled:false)) }
        for (i,d) in displays.enumerated() {
            if i>0 || !children.isEmpty { children.append(.separator("res.sep.\(i)")) }
            children+=items(d,showName:displays.count>1)
        }
        return MenuItemModel(kind:.submenu,id:"resolution",title:lk("分辨率"),symbol:"rectangle.expand.vertical",children:children)
    }
}

/// Read-only probe: every public mode of every display, written to the diagnostics log.
public enum ResolutionProbe {
    public struct Entry: Equatable {
        public var id: UInt32
        public var key: String
        public var builtIn: Bool
        public var current: LiveMode?
        public var modes: [LiveMode]
        public init(id: UInt32,key: String,builtIn: Bool,current: LiveMode?,modes: [LiveMode]) { self.id=id; self.key=key; self.builtIn=builtIn; self.current=current; self.modes=modes }
    }
    /// Changes only when a display, its current mode or its mode list changes (the log is written once per change).
    public static func signature(_ entries: [Entry]) -> String {
        entries.sorted{ $0.id<$1.id }.map{ "\($0.key)#\($0.id):\($0.current?.id ?? -1):\($0.modes.count)" }.joined(separator:"|")
    }
    /// 0.6.19: what one display's mode list contains (not which mode is current). The full list is written once per
    /// content; plugging the same monitor in again only writes its one-line summary.
    public static func modesSignature(_ e: Entry) -> String {
        e.key+"="+e.modes.sorted{ $0.id<$1.id }.map{ "\($0.id):\($0.spec.logText):\($0.usable)" }.joined(separator:",")
    }
    /// `listed`: `modesSignature`s already written (their mode list is not repeated).
    public static func lines(_ entries: [Entry],reason: String,listed: Set<String>=[]) -> [String] {
        var out=["resolution-probe (\(reason)): \(entries.count) display(s), public CoreGraphics mode list"]
        for e in entries.sorted(by:{ $0.id<$1.id }) {
            let known=listed.contains(modesSignature(e))
            out.append("resolution-probe: display \(e.id) key=\(e.key) builtIn=\(e.builtIn) current=\(e.current.map{ "[\($0.id)] \($0.spec.logText)" } ?? "unknown") modes=\(e.modes.count) usable=\(e.modes.filter(\.usable).count)\(known ? " (mode list unchanged, not repeated)" : "")")
            if known { continue }
            for m in e.modes.sorted(by:{ ($0.spec.pointWidth,$0.spec.pointHeight,$0.spec.pixelWidth,$0.spec.refreshRate,$0.id) > ($1.spec.pointWidth,$1.spec.pointHeight,$1.spec.pixelWidth,$1.spec.refreshRate,$1.id) }) {
                out.append("resolution-probe:   [\(m.id)] \(m.spec.logText)\(m.usable ? "" : " not-for-desktop")\(m.id==e.current?.id ? " current" : "")")
            }
        }
        return out
    }
}
