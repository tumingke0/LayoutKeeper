// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// One name for a monitor everywhere (layouts, live records, resolution, window memory, scenes).
///
/// `key` is the monitor's hardware key (`MonitorIdentity.key`, "monitor-vendor-model-serial"), so every existing
/// record keeps working. `twin` is set only while two or more connected monitors share that key (same model, no
/// readable serial number). It is taken, in this order, from:
///   1. the port on the Mac ("port-usb-c-1"), when every twin has its own;
///   2. the position, left to right, then top to bottom ("pos-1", "pos-2");
///   3. the runtime display UUID ("uuid-…"), valid for this boot only. Such a monitor is `ambiguous`: nothing is
///      restored or switched for it automatically.
/// String form: `key` or `key~twin`. The arrangement presets' older "key#UUID" form is still read.
public struct DisplayRef: Hashable, Comparable, CustomStringConvertible, Codable {
    public var key: String
    public var twin: String?
    public init(key: String,twin: String?=nil) { self.key=key; self.twin=twin }
    public init(string: String) {
        if let i=string.firstIndex(of:"~") { key=String(string[..<i]); twin=String(string[string.index(after:i)...]) }
        else if let i=string.firstIndex(of:"#") { key=String(string[..<i]); twin="uuid-"+string[string.index(after:i)...].uppercased() }
        else { key=string; twin=nil }
        if twin?.isEmpty == true { twin=nil }
    }
    public var string: String { twin.map{ "\(key)~\($0)" } ?? key }
    public var description: String { string }
    /// Told apart only by this boot's display UUID.
    public var byUUID: Bool { twin?.hasPrefix("uuid-") == true }
    public static func < (a: DisplayRef,b: DisplayRef) -> Bool { a.string<b.string }
    public init(from decoder: Decoder) throws { self.init(string:try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var c=encoder.singleValueContainer(); try c.encode(string) }
}

/// What is known about one connected display when refs are handed out.
public struct DisplayRefInput: Equatable {
    /// Runtime display UUID.
    public var token: String
    public var key: String
    public var portID: String?
    /// Top-left corner in global coordinates.
    public var x: Double; public var y: Double
    public init(token: String,key: String,portID: String?=nil,x: Double,y: Double) { self.token=token; self.key=key; self.portID=portID; self.x=x; self.y=y }
}

public struct DisplayRefAssignment: Equatable {
    /// Runtime token (uppercased) → ref.
    public var refs: [String:DisplayRef]
    /// Tokens of monitors that could only be told apart by UUID.
    public var ambiguous: Set<String>
    /// Tokens of twins → their place among the twins, for names like 「DELL（左边）」.
    public var labels: [String:TwinLabel]
    public init(refs: [String:DisplayRef]=[:],ambiguous: Set<String>=[],labels: [String:TwinLabel]=[:]) { self.refs=refs; self.ambiguous=ambiguous; self.labels=labels }
    public func ref(_ token: String) -> DisplayRef? { refs[token.uppercased()] }
    public func isAmbiguous(_ token: String) -> Bool { ambiguous.contains(token.uppercased()) }
    /// Keys with two or more connected monitors.
    public var twinKeys: Set<String> { Set(refs.values.filter{ $0.twin != nil }.map(\.key)) }
}

/// Where one twin is among its twins.
public enum TwinLabel: Equatable {
    case left, right, above, below, nth(Int)
    public func name(_ base: String) -> String {
        switch self {
        case .left: return lk("%@（左边）",base)
        case .right: return lk("%@（右边）",base)
        case .above: return lk("%@（上方）",base)
        case .below: return lk("%@（下方）",base)
        case .nth(let n): return lk("%@（第 %@ 块）",base,"\(n)")
        }
    }
}

public enum DisplayRefs {
    static func clean(_ s: String) -> String {
        String(s.lowercased().map{ $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" })
    }
    /// - Parameter twinsAllowed: false (the multi-monitor beta is off): twins stay "can't tell apart", as before.
    public static func assign(_ inputs: [DisplayRefInput],twinsAllowed: Bool=MultiMonitorBeta.enabled) -> DisplayRefAssignment {
        var out=DisplayRefAssignment()
        for (key,group) in Dictionary(grouping:inputs,by:\.key) {
            if group.count==1 { out.refs[group[0].token.uppercased()]=DisplayRef(key:key); continue }
            guard twinsAllowed else {
                for d in group { out.refs[d.token.uppercased()]=DisplayRef(key:key,twin:"uuid-"+d.token.uppercased()); out.ambiguous.insert(d.token.uppercased()) }
                continue
            }
            let ordered=group.sorted{ ($0.x,$0.y,$0.token)<($1.x,$1.y,$1.token) }
            // Names by position, whatever the ref is taken from.
            let xs=Set(ordered.map(\.x)), ys=Set(ordered.map(\.y))
            for (i,d) in ordered.enumerated() {
                let label: TwinLabel
                if ordered.count==2 && xs.count==2 { label = i==0 ? .left : .right }
                else if ordered.count==2 && ys.count==2 { label = ordered.sorted{ $0.y<$1.y }[0].token==d.token ? .above : .below }
                else { label = .nth(i+1) }
                out.labels[d.token.uppercased()]=label
            }
            let ports=group.compactMap{ $0.portID.flatMap{ $0.isEmpty ? nil : clean($0) } }
            if ports.count==group.count && Set(ports).count==group.count {
                for d in group { out.refs[d.token.uppercased()]=DisplayRef(key:key,twin:"port-"+clean(d.portID!)) }
            } else if Set(ordered.map{ "\($0.x),\($0.y)" }).count==group.count {
                for (i,d) in ordered.enumerated() { out.refs[d.token.uppercased()]=DisplayRef(key:key,twin:"pos-\(i+1)") }
            } else {
                for d in group {
                    out.refs[d.token.uppercased()]=DisplayRef(key:key,twin:"uuid-"+d.token.uppercased())
                    out.ambiguous.insert(d.token.uppercased())
                }
            }
        }
        return out
    }
    /// The screen-combination key: every ref, sorted, joined by "+". nil when a ref repeats.
    public static func setKey(_ refs: [DisplayRef]) -> String? {
        let s=refs.map(\.string)
        guard !s.isEmpty,Set(s).count==s.count else { return nil }
        return s.sorted().joined(separator:"+")
    }
}

/// Old records name monitors by plain key (or "key#UUID" in arrangement presets). New ones use `DisplayRef.string`,
/// which is the same plain key for every monitor without a twin, so nothing changes for them.
public enum DisplayRefMigration {
    public enum Result: Equatable {
        /// Use as is.
        case keep
        /// Use this ref string instead.
        case rename(String)
        /// A plain key while two monitors with that key are connected: not given to either one.
        case undecided
    }
    public static func migrate(_ old: String,live: DisplayRefAssignment) -> Result {
        let r=DisplayRef(string:old)
        if r.twin == nil { return live.twinKeys.contains(r.key) ? .undecided : .keep }
        if r.byUUID,let uuid=r.twin?.dropFirst("uuid-".count),let now=live.ref(String(uuid)),now.key==r.key {
            return now.string==old ? .keep : .rename(now.string)
        }
        return old.contains("#") ? .rename(r.string) : .keep
    }
    /// Renames the keys of a dictionary that can be migrated; undecided and unknown entries stay untouched.
    public static func migrateKeys<V>(_ dict: [String:V],live: DisplayRefAssignment) -> [String:V] {
        var out=dict
        for (k,v) in dict {
            if case .rename(let n)=migrate(k,live:live),out[n] == nil { out[n]=v; out[k]=nil }
        }
        return out
    }
    /// One screen-combination key ("a+b") from older data, rewritten with migrated refs; nil when it can't be decided.
    public static func migrateSetKey(_ old: String,live: DisplayRefAssignment) -> String? {
        var parts=[String]()
        for p in old.split(separator:"+").map(String.init) {
            switch migrate(p,live:live) {
            case .keep: parts.append(p)
            case .rename(let n): parts.append(n)
            case .undecided: return nil
            }
        }
        return DisplayRefs.setKey(parts.map{ DisplayRef(string:$0) })
    }
}

/// 「多块外接屏（测试）」. Off by default. While off, everything behaves as with a single external monitor:
/// same-model twins can't be told apart and two or more external monitors are not handled.
public enum MultiMonitorBeta {
    public static let preferenceKey="multiMonitorBeta"
    nonisolated(unsafe) public static var enabled=false
}

extension LiveDisplay {
    public var refInput: DisplayRefInput { DisplayRefInput(token:uuid,key:key,portID:portID,x:Double(x),y:Double(y)) }
}

extension ResolutionProfile {
    /// Keys in the older "key#UUID" form become refs; plain keys stay (they are refs already).
    public func migrated(live: DisplayRefAssignment) -> ResolutionProfile {
        var p=self
        p.entries=DisplayRefMigration.migrateKeys(entries,live:live)
        p.policy=DisplayRefMigration.migrateKeys(policy,live:live)
        return p
    }
}

extension LayoutScene {
    /// Screen keys in scenes become refs. Undecided ones (a plain key while its twins are connected) stay as they
    /// are, so they match neither twin.
    public func migrated(live: DisplayRefAssignment) -> LayoutScene {
        func one(_ k: String) -> String { if case .rename(let n)=DisplayRefMigration.migrate(k,live:live) { return n }; return k }
        var s=self
        s.layout.screen=layout.screen.map(one)
        s.triggerScreens=triggerScreens.map(one)
        return s
    }
}
