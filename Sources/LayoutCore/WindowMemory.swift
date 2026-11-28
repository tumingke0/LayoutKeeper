// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 「应用重开后窗口回原位」: where each app's windows were, on every screen, so a window can go back there when the app
/// is quit and opened again. One file per screen combination (only the built-in screen, built-in + office monitor, …):
/// positions from one combination are never used for another. Kept on this Mac only, like the live records.

/// A connected display in CoreGraphics global coordinates (points, top-left origin; the same space as AX frames).
public struct DisplayBounds: Equatable {
    public var key: String
    public var frame: Rect
    public init(key: String,frame: Rect) { self.key=key; self.frame=frame }
}

/// One window: which display it was on and where, relative to that display's top-left corner.
public struct WindowMemo: Codable, Equatable {
    public var selector: WindowSelector
    public var displayKey: String
    public var frame: Rect
    public init(selector: WindowSelector,displayKey: String,frame: Rect) { self.selector=selector; self.displayKey=displayKey; self.frame=frame }
}

public struct AppMemory: Codable, Equatable {
    public var lastSeen: Date
    public var windows: [WindowMemo]
    public init(lastSeen: Date,windows: [WindowMemo]) { self.lastSeen=lastSeen; self.windows=windows }
}

public struct WindowMemoryFile: Codable, Equatable {
    public static let currentSchema=1
    public var schemaVersion: Int
    public var screenSet: String
    /// Keyed by bundle ID.
    public var apps: [String:AppMemory]
    public init(screenSet: String,apps: [String:AppMemory] = [:]) { schemaVersion=Self.currentSchema; self.screenSet=screenSet; self.apps=apps }
}

public enum WindowMemory {
    public static let maxWindowsPerApp=40
    /// Apps not seen for this long are forgotten.
    public static let maxAge: TimeInterval=30*86_400
    /// An app that started less than this long ago is not recorded yet: its windows may still be at their default
    /// places, waiting to be put back.
    public static let launchQuiet: TimeInterval=20

    /// "builtin+monitor-1-2-3". nil when two connected displays share a key (same model without a readable serial):
    /// they can't be told apart, so nothing is recorded or restored.
    public static func screenSetKey(_ keys: [String]) -> String? {
        guard !keys.isEmpty,Set(keys).count==keys.count else { return nil }
        return keys.sorted().joined(separator:"+")
    }
    static func overlap(_ a: Rect,_ b: Rect) -> Double {
        let w=min(a.x+a.width,b.x+b.width)-max(a.x,b.x), h=min(a.y+a.height,b.y+b.height)-max(a.y,b.y)
        return w>0 && h>0 ? w*h : 0
    }
    /// The display showing most of the window (nil when it is on none).
    public static func display(for frame: Rect,in displays: [DisplayBounds]) -> DisplayBounds? {
        let best=displays.map{ ($0,overlap(frame,$0.frame)) }.max{ $0.1<$1.1 }
        guard let best,best.1>0 else { return nil }
        return best.0
    }
    /// Ordinary windows only (no minimized, full-screen, panels or dialogs), grouped by app, positions relative to
    /// their display. Order is kept (the scan's order).
    public static func memos(_ windows: [ObservedWindow],displays: [DisplayBounds]) -> [String:[WindowMemo]] {
        var out=[String:[WindowMemo]]()
        for w in windows where w.ordinary && !w.minimized && !w.fullScreen && w.frame.valid {
            guard let d=display(for:w.frame,in:displays) else { continue }
            let rel=Rect(w.frame.x-d.frame.x,w.frame.y-d.frame.y,w.frame.width,w.frame.height)
            out[w.selector.bundleID,default:[]].append(WindowMemo(selector:w.selector,displayKey:d.key,frame:rel))
        }
        return out
    }
    /// Screen position of a remembered window on the displays connected now (nil: its display is not connected).
    public static func absolute(_ m: WindowMemo,displays: [DisplayBounds]) -> Rect? {
        guard let d=displays.first(where:{ $0.key==m.displayKey }) else { return nil }
        return Rect(d.frame.x+m.frame.x,d.frame.y+m.frame.y,m.frame.width,m.frame.height)
    }
}

extension WindowMemoryFile {
    /// A scan of some apps. An app's entry is replaced only by a scan that saw at least one of its windows: an empty
    /// scan (the app is quitting, its windows are closing) never erases what was remembered.
    /// Returns the bundle IDs whose entry changed.
    @discardableResult public mutating func merge(_ scanned: [String:[WindowMemo]],at now: Date) -> [String] {
        var changed=[String]()
        for (bundle,list) in scanned where !list.isEmpty {
            let kept=Array(list.prefix(WindowMemory.maxWindowsPerApp))
            if apps[bundle]?.windows != kept { changed.append(bundle) }
            apps[bundle]=AppMemory(lastSeen:now,windows:kept)
        }
        return changed.sorted()
    }
    /// Forgets apps not seen for `WindowMemory.maxAge`. Returns how many were dropped.
    @discardableResult public mutating func prune(now: Date) -> Int {
        let before=apps.count
        apps=apps.filter{ now.timeIntervalSince($0.value.lastSeen)<=WindowMemory.maxAge }
        return before-apps.count
    }
}

/// Many apps starting at once (login, after a restart, a launcher opening a set of apps): nothing is moved then.
public struct LaunchStorm {
    public static let window: TimeInterval=10
    public static let threshold=4
    public private(set) var launches: [Date]=[]
    public init() {}
    /// Notes one app launch; true when it is part of a storm (this one included).
    public mutating func note(at now: Date) -> Bool {
        launches=launches.filter{ now.timeIntervalSince($0)<Self.window }+[now]
        return launches.count>=Self.threshold
    }
    /// The Mac started (or the user logged in) less than this long ago: login items are still opening.
    public static let bootQuiet: TimeInterval=180
    public static func justBooted(uptime: TimeInterval) -> Bool { uptime<bootQuiet }
}
