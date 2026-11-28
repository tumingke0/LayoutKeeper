// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation
import LayoutCore

/// Puts one window at a frame and reads it back. Built on `AXWindows.setFrame`, which refuses when the window moved
/// since the caller read it (the user dragged it). Not thread-safe: call it on the queue that owns `windows`, with a
/// window from the same instance's latest scan. `windows.writesApproved` must be true.
public final class WindowPlacer {
    public let windows: AXWindows
    public init(windows: AXWindows) { self.windows=windows }

    /// - Parameters:
    ///   - skipWithin: a window already this close to `target` is not written.
    ///   - readbacks: how many times to read it back (`interval` apart) before calling it failed.
    public func place(_ window: ObservedWindow,to target: Rect,skipWithin: Double=PlacementCheck.accept,readbacks: Int=6,interval: useconds_t=100_000) -> PlacementCheck.Verdict {
        if window.frame.near(target,tolerance:skipWithin) { return .alreadyThere }
        do { try windows.setFrame(window:window,to:target) }
        catch let e as RestoreCheckFailure { return PlacementCheck.verdict(forWriteFailure:e.reason) }
        catch { return .failed(String(describing:error)) }
        var last: Rect?
        for attempt in 0..<max(1,readbacks) {
            if attempt>0 { usleep(interval) }
            guard let fresh=try? windows.readWindow(token:window.token) else { return .failed("window closed") }
            last=fresh.frame
            if PlacementCheck.landed(fresh.frame,target:target) {
                // Some apps snap back a moment later: one more reading must agree.
                usleep(interval*2)
                let again=try? windows.readWindow(token:window.token)
                if PlacementCheck.landed(again?.frame,target:target) { return .placed }
                last=again?.frame
            }
        }
        return .failed("read back at \(last.map{ "\(Int($0.x)),\(Int($0.y)) \(Int($0.width))x\(Int($0.height))" } ?? "nothing")")
    }
}
