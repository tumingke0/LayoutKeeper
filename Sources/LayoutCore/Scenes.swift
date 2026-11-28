// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 「场景」: quit some apps, open some apps, then put windows where a saved layout has them. Stored in
/// `scenes.json` in the data folder. Lives next to 「切换版式」, which is unchanged.

public enum SceneTriggerMode: String, Codable, CaseIterable {
    case off, ask, auto
    public var title: String {
        switch self { case .off: return lk("不运行"); case .ask: return lk("先问我"); case .auto: return lk("自动运行") }
    }
}

/// Where the windows go. `screen` is the monitor key the layout belongs to; `id` names a 版式 by file (stable across
/// renames).
public struct SceneLayout: Codable, Equatable, Hashable {
    public enum Kind: String, Codable { case none, current, named, live }
    public var kind: Kind
    public var screen: String?
    public var id: String?
    public init(kind: Kind,screen: String?=nil,id: String?=nil) { self.kind=kind; self.screen=screen; self.id=id }
    public static let none=SceneLayout(kind:.none)
}

public struct LayoutScene: Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// Bundle IDs, in order.
    public var openApps: [String]
    public var quitApps: [String]
    public var layout: SceneLayout
    public var trigger: SceneTriggerMode
    /// Monitor keys that run this scene when connected.
    public var triggerScreens: [String]
    public init(id: String=UUID().uuidString,name: String,openApps: [String]=[],quitApps: [String]=[],layout: SceneLayout = .none,trigger: SceneTriggerMode = .off,triggerScreens: [String]=[]) {
        self.id=id; self.name=name; self.openApps=openApps; self.quitApps=quitApps; self.layout=layout; self.trigger=trigger; self.triggerScreens=triggerScreens
    }
    enum CodingKeys: String, CodingKey { case id, name, openApps, quitApps, layout, trigger, triggerScreens }
    /// Missing fields take their defaults, so a file from a later version with fewer or more fields still opens.
    public init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy:CodingKeys.self)
        id=try c.decode(String.self,forKey:.id)
        name=try c.decodeIfPresent(String.self,forKey:.name) ?? ""
        openApps=try c.decodeIfPresent([String].self,forKey:.openApps) ?? []
        quitApps=try c.decodeIfPresent([String].self,forKey:.quitApps) ?? []
        layout=(try? c.decodeIfPresent(SceneLayout.self,forKey:.layout)) ?? .none
        trigger=(try? c.decodeIfPresent(SceneTriggerMode.self,forKey:.trigger)) ?? .off
        triggerScreens=try c.decodeIfPresent([String].self,forKey:.triggerScreens) ?? []
    }

    /// Why the scene can't be saved (empty: it can).
    public var problems: [String] {
        var p=[String]()
        if name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { p.append(lk("需要一个名称")) }
        if !Set(openApps).isDisjoint(with:quitApps) { p.append(lk("同一个应用不能既打开又退出")) }
        if trigger != .off && triggerScreens.isEmpty { p.append(lk("选一块接上时运行的屏幕")) }
        if layout.kind != .none && layout.screen == nil { p.append(lk("选一个布局")) }
        if layout.kind == .named && layout.id == nil { p.append(lk("选一个布局")) }
        return p
    }
    /// 「3 个应用 · 布局」.
    public var summary: String {
        var parts=[String]()
        if !openApps.isEmpty { parts.append(lk("打开 %@ 个应用","\(openApps.count)")) }
        if !quitApps.isEmpty { parts.append(lk("退出 %@ 个应用","\(quitApps.count)")) }
        if layout.kind != .none { parts.append(lk("布局")) }
        return parts.isEmpty ? lk("什么也不做") : parts.joined(separator:" · ")
    }
}

public struct SceneFile: Codable, Equatable {
    public static let currentSchema=1
    public var schemaVersion: Int
    public var scenes: [LayoutScene]
    public init(scenes: [LayoutScene]) { schemaVersion=Self.currentSchema; self.scenes=scenes }
}

public enum SceneStore {
    public struct NewerFile: Error, CustomStringConvertible { public var description: String { "scenes.json is from a newer version" } }
    public static func decode(_ data: Data) throws -> [LayoutScene] {
        let file=try JSONDecoder().decode(SceneFile.self,from:data)
        // A newer file is left alone (never rewritten by an older app).
        guard file.schemaVersion<=SceneFile.currentSchema else { throw NewerFile() }
        return file.scenes
    }
    public static func encode(_ scenes: [LayoutScene]) throws -> Data {
        let e=JSONEncoder(); e.outputFormatting=[.prettyPrinted,.sortedKeys]
        return try e.encode(SceneFile(scenes:scenes))
    }
}

// MARK: Running

public enum SceneStep: Equatable {
    case quit(String), open(String), layout(SceneLayout)
}

public enum ScenePlanner {
    /// Fixed order: quit, open, (wait for windows), layout. Apps already in the wanted state are left out.
    public static func steps(_ scene: LayoutScene,running: Set<String>) -> [SceneStep] {
        var s=[SceneStep]()
        var seen=Set<String>()
        for b in scene.quitApps where running.contains(b) && seen.insert(b).inserted { s.append(.quit(b)) }
        for b in scene.openApps where !running.contains(b) && seen.insert(b).inserted { s.append(.open(b)) }
        if scene.layout.kind != .none { s.append(.layout(scene.layout)) }
        return s
    }
}

/// What a run did, for the result notice.
public struct SceneOutcome: Equatable {
    public var total: Int
    public var done=0
    public var notes: [String]=[]
    public init(total: Int) { self.total=total }
    public mutating func succeeded() { done+=1 }
    public mutating func failed(_ note: String) { notes.append(note) }
    /// Not a step failing (waiting for a window, a skipped window): reported, counted nowhere.
    public mutating func note(_ note: String) { notes.append(note) }
    public func title(_ name: String) -> String {
        lk("「%@」完成 %@/%@",name,"\(done)","\(total)")
    }
    public var detail: String? { notes.isEmpty ? nil : notes.joined(separator:"\n") }
}

/// Windows of a saved layout matched to open windows, one app at a time (document, then title, then the only one left).
public enum SceneLayoutPlan {
    public static let skipWithin: Double=4
    /// - Parameters:
    ///   - external: visible frame of the monitor the layout belongs to; builtIn: the built-in screen's.
    public static func plan(saved: [SavedWindow],windows: [ObservedWindow],external: Rect?,builtIn: Rect?) -> (moves: [RelaunchPlan.Move],unplaced: Int) {
        var memos=[String:[WindowMemo]]()
        var unplaced=0
        for s in saved {
            guard let area=s.displayRole == .external ? external : builtIn else { unplaced+=1; continue }
            memos[s.selector.bundleID,default:[]].append(WindowMemo(selector:s.selector,displayKey:s.displayRole.rawValue,frame:s.normalizedFrame.fitted(in:area)))
        }
        var moves=[RelaunchPlan.Move]()
        for (bundle,list) in memos.sorted(by:{ $0.key<$1.key }) {
            let open=windows.filter{ $0.selector.bundleID==bundle }
            let pairs=RelaunchPlan.match(list,open)
            unplaced+=list.count-pairs.count
            for (m,w) in pairs where !w.frame.near(m.frame,tolerance:skipWithin) { moves.append(RelaunchPlan.Move(window:w,target:m.frame)) }
        }
        return (moves,unplaced)
    }
}

/// Connecting a screen: which scene takes over, and at most once a minute per screen (a flaky cable reconnecting).
public struct SceneConnectGate {
    public static let window: TimeInterval=60
    public private(set) var last=[String:Date]()
    public init() {}
    public static func scene(for key: String,in scenes: [LayoutScene]) -> LayoutScene? {
        scenes.first{ $0.trigger != .off && $0.triggerScreens.contains(key) }
    }
    public enum Decision: Equatable {
        /// No scene for this screen: the usual restore runs.
        case none
        /// The scene ran less than a minute ago: neither it nor the restore runs again.
        case recentlyRan(LayoutScene)
        case run(LayoutScene), ask(LayoutScene)
    }
    /// A screen connected and settled. A screen with a scene trigger never gets the usual restore as well.
    public mutating func decide(_ key: String,scenes: [LayoutScene],at now: Date) -> Decision {
        guard let s=Self.scene(for:key,in:scenes) else { return .none }
        guard allow(key,at:now) else { return .recentlyRan(s) }
        return s.trigger == .auto ? .run(s) : .ask(s)
    }
    /// True when the screen may run its scene now (and notes it).
    public mutating func allow(_ key: String,at now: Date) -> Bool {
        if let t=last[key],now.timeIntervalSince(t)<Self.window { return false }
        last[key]=now; return true
    }
}

/// Undo of the last run: windows back, quit apps reopened, opened apps offered for closing.
public struct SceneUndo: Equatable {
    public var sceneName: String
    public var quit: [String]
    public var opened: [String]
    public var moves: TidyRecord?
    public init(sceneName: String,quit: [String],opened: [String],moves: TidyRecord?) { self.sceneName=sceneName; self.quit=quit; self.opened=opened; self.moves=moves }
    public var isEmpty: Bool { quit.isEmpty && opened.isEmpty && (moves?.moves.isEmpty ?? true) }
}

/// 「场景」 submenu in the menu bar.
public struct SceneMenu: Equatable {
    public struct Entry: Equatable {
        public var id: String; public var name: String; public var checked: Bool
        public init(id: String,name: String,checked: Bool) { self.id=id; self.name=name; self.checked=checked }
    }
    /// No dots: "…@scene.run" next to another string in the binary reads as an e-mail address to the privacy gate.
    public static let runPrefix="scene-run-"
    public static let undoID="scene-undo"
    public static let manageID="scene-manage"
    public var scenes: [Entry]
    public var block: String?
    public var canUndo: Bool
    public init(scenes: [Entry],block: String?,canUndo: Bool) { self.scenes=scenes; self.block=block; self.canUndo=canUndo }
    public var menuItem: MenuItemModel {
        var children=scenes.map { MenuItemModel(kind:.action,id:Self.runPrefix+$0.id,title:$0.name,enabled:block == nil,reason:block,checked:$0.checked) }
        if !children.isEmpty { children.append(.separator("scene-sep")) }
        if canUndo { children.append(MenuItemModel(kind:.action,id:Self.undoID,title:lk("回到运行场景之前"),enabled:block == nil,reason:block)) }
        children.append(MenuItemModel(kind:.action,id:Self.manageID,title:lk("管理场景…")))
        return MenuItemModel(kind:.submenu,id:"scenes",title:lk("场景"),symbol:"play.rectangle.on.rectangle",children:children)
    }
}
