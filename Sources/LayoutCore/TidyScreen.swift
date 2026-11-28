// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// 「整理当前屏幕」: lay the ordinary windows of one screen's current desktop out in a grid, once, on request.
public enum TidyLayout {
    /// Space between neighbouring windows. Nothing is left around the outside: one window fills the whole area.
    public static let gap: Double=8
    /// A cell smaller than this is not worth making; the tidy is refused instead.
    public static let minCell=(width: 240.0,height: 160.0)
    /// Windows moved by brute-force best pairing up to this many; more use a greedy pairing.
    static let exactLimit=7

    /// Splits `length` into `count` parts with `gap` between them; returns (start, size) pairs on whole points.
    static func split(from start: Double,length: Double,count: Int,gap: Double) -> [(Double,Double)] {
        let size=(length-gap*Double(count-1))/Double(count)
        return (0..<count).map { i in
            let a=(start+Double(i)*(size+gap)).rounded(), b=(start+Double(i)*(size+gap)+size).rounded()
            return (a,max(1,b-a))
        }
    }
    static func row(_ area: Rect,top: Double,height: Double,count: Int,gap: Double) -> [Rect] {
        split(from:area.x,length:area.width,count:count,gap:gap).map { Rect($0.0,top,$0.1,height) }
    }
    /// Columns for `n` windows (5 or more): the grid whose cells are closest to a 1.4 : 1 window, with a small
    /// penalty for empty cells in the last row.
    public static func columns(for n: Int,in area: Rect) -> Int {
        var best=(cols: 1,score: Double.infinity)
        for cols in 1...n {
            let rows=(n+cols-1)/cols
            let aspect=(area.width/Double(cols))/(area.height/Double(rows))
            let score=abs(log(aspect/1.4))+0.15*Double(rows*cols-n)
            if score<best.score-1e-9 { best=(cols,score) }
        }
        return best.cols
    }
    /// One slot per window, in no particular order. nil when `count` is 0 or the cells would be too small.
    public static func slots(count n: Int,in area: Rect,gap: Double=TidyLayout.gap) -> [Rect]? {
        guard n>0,area.valid else { return nil }
        let out: [Rect]
        switch n {
        case 1: out=[Rect(area.x.rounded(),area.y.rounded(),area.width.rounded(.down),area.height.rounded(.down))]
        case 2: out=row(area,top:area.y.rounded(),height:area.height.rounded(.down),count:2,gap:gap)
        case 3:
            let cols=split(from:area.x,length:area.width,count:2,gap:gap), rows=split(from:area.y,length:area.height,count:2,gap:gap)
            out=[Rect(cols[0].0,rows[0].0,cols[0].1,rows[1].0+rows[1].1-rows[0].0),
                 Rect(cols[1].0,rows[0].0,cols[1].1,rows[0].1),
                 Rect(cols[1].0,rows[1].0,cols[1].1,rows[1].1)]
        default:
            let cols=n==4 ? 2 : columns(for:n,in:area), rowCount=(n+cols-1)/cols
            let rows=split(from:area.y,length:area.height,count:rowCount,gap:gap)
            var r=[Rect]()
            for (i,line) in rows.enumerated() {
                // The last row may be short: its windows share the full width.
                let inRow=i<rowCount-1 ? cols : n-cols*(rowCount-1)
                r+=row(area,top:line.0,height:line.1,count:inRow,gap:gap)
            }
            out=r
        }
        guard out.allSatisfy({ $0.width>=minCell.width && $0.height>=minCell.height }) else { return nil }
        return out
    }

    static func center(_ r: Rect) -> (Double,Double) { (r.x+r.width/2,r.y+r.height/2) }
    static func cost(_ w: ObservedWindow,_ s: Rect) -> Double {
        let a=center(w.frame), b=center(s); return (a.0-b.0)*(a.0-b.0)+(a.1-b.1)*(a.1-b.1)
    }
    /// Pairs windows with slots so that windows stay near where they were (smallest total distance).
    public static func assign(_ windows: [ObservedWindow],to slots: [Rect]) -> [(window: ObservedWindow,slot: Rect)] {
        let ws=windows.sorted{ ($0.frame.x,$0.frame.y,$0.token)<($1.frame.x,$1.frame.y,$1.token) }
        guard ws.count==slots.count else { return [] }
        var order=[Int]()
        if ws.count<=exactLimit {
            var best=Double.infinity, bestOrder=[Int]()
            func walk(_ chosen: [Int],_ cost: Double) {
                if cost>=best { return }
                if chosen.count==ws.count { best=cost; bestOrder=chosen; return }
                let i=chosen.count
                for s in slots.indices where !chosen.contains(s) { walk(chosen+[s],cost+Self.cost(ws[i],slots[s])) }
            }
            walk([],0)
            order=bestOrder
        } else {
            var pairs=[(Double,Int,Int)]()
            for i in ws.indices { for s in slots.indices { pairs.append((cost(ws[i],slots[s]),i,s)) } }
            pairs.sort{ ($0.0,$0.1,$0.2)<($1.0,$1.1,$1.2) }
            var usedW=Set<Int>(), usedS=Set<Int>(); order=Array(repeating:0,count:ws.count)
            for p in pairs where !usedW.contains(p.1) && !usedS.contains(p.2) { order[p.1]=p.2; usedW.insert(p.1); usedS.insert(p.2) }
        }
        return ws.indices.map { (ws[$0],slots[order[$0]]) }
    }

    /// Windows that take part: ordinary, shown, not full screen, and on exactly the desktop that is showing.
    public static func candidates(_ windows: [ObservedWindow],activeSpace: UInt64) -> [ObservedWindow] {
        windows.filter { $0.ordinary && !$0.minimized && !$0.fullScreen && $0.frame.valid && $0.spaceIDs == [activeSpace] }
    }
}

/// What the last tidy changed, so it can be undone once.
public struct TidyRecord: Equatable {
    public struct Move: Equatable {
        public var token: String; public var bundleID: String; public var startedAt: Date?
        public var original: Rect; public var placed: Rect
        public init(token: String,bundleID: String,startedAt: Date?,original: Rect,placed: Rect) { self.token=token; self.bundleID=bundleID; self.startedAt=startedAt; self.original=original; self.placed=placed }
    }
    /// Screen combination at the time; an undo on other screens would put windows at positions of another setup.
    public var screenSet: String
    public var moves: [Move]
    public var at: Date
    public init(screenSet: String,moves: [Move],at: Date) { self.screenSet=screenSet; self.moves=moves; self.at=at }

    /// A window goes back only when it is the same one (token, app, process start) and still where the tidy put it.
    public static let tolerance: Double=6
    public func undoPlan(windows: [ObservedWindow]) -> (restore: [(window: ObservedWindow,to: Rect)],skipped: Int) {
        var restore=[(window: ObservedWindow,to: Rect)](), skipped=0
        for m in moves {
            guard let w=windows.first(where:{ $0.token==m.token && $0.selector.bundleID==m.bundleID && $0.processStartedAt==m.startedAt }),
                  w.ordinary,!w.minimized,!w.fullScreen,w.frame.near(m.placed,tolerance:Self.tolerance) else { skipped+=1; continue }
            restore.append((w,m.original))
        }
        return (restore,skipped)
    }
}
