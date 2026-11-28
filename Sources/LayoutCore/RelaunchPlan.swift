// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// Which reopened window goes where. Pairing is strict: a window is moved only when it can be told apart from the
/// app's other windows (its document, then its title, then "the only window left on both sides").
public enum RelaunchPlan {
    /// A window this close to where it was (every edge within 24 pt) is left alone.
    public static let tolerance: Double=24
    /// A window that moved more than this after it first appeared was moved by the user (or by the app itself):
    /// it is not touched.
    public static let movedAfterOpen: Double=3

    public struct Move: Equatable {
        public var window: ObservedWindow; public var target: Rect
        public init(window: ObservedWindow,target: Rect) { self.window=window; self.target=target }
    }
    public struct Skip: Equatable {
        public var token: String; public var reason: String
        public init(token: String,reason: String) { self.token=token; self.reason=reason }
    }
    public struct Plan: Equatable {
        public var moves: [Move]=[]; public var skips: [Skip]=[]
        public init(moves: [Move]=[],skips: [Skip]=[]) { self.moves=moves; self.skips=skips }
    }

    static func candidate(_ w: ObservedWindow) -> Bool { w.ordinary && !w.minimized && !w.fullScreen && w.frame.valid }

    /// Pairs remembered windows with open ones. Each side is used at most once.
    public static func match(_ memos: [WindowMemo],_ windows: [ObservedWindow]) -> [(WindowMemo,ObservedWindow)] {
        var memoLeft=Array(memos.indices), winLeft=Array(windows.indices.filter{ candidate(windows[$0]) })
        var pairs=[(Int,Int)]()
        func pair(by key: (WindowSelector) -> String?) {
            var mByKey=[String:[Int]](), wByKey=[String:[Int]]()
            for i in memoLeft { if let k=key(memos[i].selector),!k.isEmpty { mByKey[k,default:[]].append(i) } }
            for i in winLeft { if let k=key(windows[i].selector),!k.isEmpty { wByKey[k,default:[]].append(i) } }
            for (k,m) in mByKey.sorted(by:{ $0.key<$1.key }) {
                guard m.count==1,let w=wByKey[k],w.count==1 else { continue }
                pairs.append((m[0],w[0]))
                memoLeft.removeAll{ $0==m[0] }; winLeft.removeAll{ $0==w[0] }
            }
        }
        pair{ $0.document }
        pair{ $0.title }
        if memoLeft.count==1,winLeft.count==1 { pairs.append((memoLeft[0],winLeft[0])) }
        return pairs.sorted{ $0.1<$1.1 }.map{ (memos[$0.0],windows[$0.1]) }
    }

    /// - Parameter firstSeen: each window's frame when it was first read after the launch.
    public static func plan(memos: [WindowMemo],windows: [ObservedWindow],displays: [DisplayBounds],firstSeen: [String:Rect]) -> Plan {
        var out=Plan()
        let paired=match(memos,windows)
        let pairedTokens=Set(paired.map{ $0.1.token })
        for w in windows where candidate(w) && !pairedTokens.contains(w.token) { out.skips.append(Skip(token:w.token,reason:"no match")) }
        for (memo,w) in paired {
            guard let target=WindowMemory.absolute(memo,displays:displays) else { out.skips.append(Skip(token:w.token,reason:"display not connected")); continue }
            guard let d=displays.first(where:{ $0.key==memo.displayKey }),WindowMemory.overlap(target,d.frame)>=0.5*target.width*target.height else {
                out.skips.append(Skip(token:w.token,reason:"would be off screen")); continue
            }
            if let first=firstSeen[w.token],!first.near(w.frame,tolerance:movedAfterOpen) { out.skips.append(Skip(token:w.token,reason:"moved after opening")); continue }
            if w.frame.near(target,tolerance:tolerance) { out.skips.append(Skip(token:w.token,reason:"already there")); continue }
            out.moves.append(Move(window:w,target:target))
        }
        return out
    }
}

/// Reading back a placed window. Shared by every feature that puts a window at a frame and must know it stayed there.
public enum PlacementCheck {
    public enum Verdict: Equatable {
        /// Already at the target before anything was written.
        case alreadyThere
        /// Written and read back at the target.
        case placed
        /// The user (or the app) moved it before the write: left alone.
        case userMoved
        /// Written but read back elsewhere, closed, or the write was refused.
        case failed(String)
    }
    /// Read-back is accepted within this (rounding, menu-bar snapping).
    public static let accept: Double=4
    public static func landed(_ reading: Rect?,target: Rect,tolerance: Double=accept) -> Bool {
        guard let reading else { return false }
        return reading.near(target,tolerance:tolerance)
    }
    /// The verdict for a failed write, from the reason AX reported.
    public static func verdict(forWriteFailure reason: String) -> Verdict {
        reason.contains("frame changed") ? .userMoved : .failed(reason)
    }
}
