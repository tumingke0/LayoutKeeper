// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 04-b: which external monitor the menu and the main window act on.
/// With the multi-monitor beta off this is exactly the old rule: the one external monitor, or none.
public enum MonitorFocus {
    public struct Candidate: Equatable, Sendable {
        /// MonitorIdentity.key (what layout files are named after).
        public var key: String
        public var token: String
        /// Left edge in global coordinates, for the default pick.
        public var x: Double
        /// It has a same-model twin connected. Layout files are per model+serial, so a twin can't get its own file yet.
        public var twin: Bool
        public init(key: String,token: String,x: Double,twin: Bool) { self.key=key; self.token=token; self.x=x; self.twin=twin }
    }
    /// Index of the monitor to act on, nil when there is none.
    /// Beta on with several monitors: the focused key when it is still connected and usable, else the leftmost usable one.
    public static func pick(_ monitors: [Candidate],enabled: Bool,focusedKey: String?) -> Int? {
        guard enabled,monitors.count>1 else { return monitors.count==1 ? 0 : nil }
        let usable=monitors.indices.filter{ !monitors[$0].twin }
        if let f=focusedKey,let i=usable.first(where:{ monitors[$0].key==f }) { return i }
        return usable.min{ (monitors[$0].x,monitors[$0].token) < (monitors[$1].x,monitors[$1].token) }
    }
    /// Re-check after a window scan that the monitor is still there.
    /// Beta off: the old check (exactly one external monitor, the same one).
    public static func stillConnected(_ current: [(key: String,token: String)],key: String,token: String,enabled: Bool) -> Bool {
        if !enabled { return current.count==1 && current[0].key==key && current[0].token==token }
        return current.contains{ $0.key==key && $0.token==token }
    }
    /// Why nothing can be saved or restored right now while several monitors are connected (nil when one can).
    public static func blocker(count: Int,picked: Bool,enabled: Bool) -> String? {
        if picked { return nil }
        if count == 0 { return lk("未连接外接屏") }
        return enabled ? lk("同型号的屏这一版还不能分别保存布局") : lk("目前只支持一块外接屏")
    }
}

/// The 「当前外接屏」 submenu (beta on, two or more external monitors).
public struct MonitorFocusMenu: Equatable {
    public struct Entry: Equatable {
        public var name: String
        public var active: Bool
        /// Why it can't be chosen (same-model twin); nil when it can.
        public var blocked: String?
        public init(name: String,active: Bool,blocked: String? = nil) { self.name=name; self.active=active; self.blocked=blocked }
    }
    public var entries: [Entry]
    public init(entries: [Entry]) { self.entries=entries }
    public static let prefix="monitorFocus-"
    public func item() -> MenuItemModel {
        let children=entries.enumerated().map { i,e in
            MenuItemModel(kind:.action,id:Self.prefix+"\(i)",title:e.name,enabled:e.blocked == nil,reason:e.blocked,checked:e.active)
        }
        return MenuItemModel(kind:.submenu,id:"monitorFocus",title:lk("当前外接屏"),symbol:"display",children:children)
    }
}
