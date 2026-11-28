// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import CoreGraphics
import LayoutCore

/// Display mode (resolution) reads and writes, public CoreGraphics API only: CGDisplayCopyAllDisplayModes,
/// CGDisplayCopyDisplayMode, CGBeginDisplayConfiguration / CGConfigureDisplayWithDisplayMode /
/// CGCompleteDisplayConfiguration. No private display API and nothing sent to the monitor (no DDC).
public enum DisplayModeIO {
    /// Also list the 1x copies of HiDPI modes, so the list is the same one System Settings can show.
    private static var listOptions: CFDictionary { [kCGDisplayShowDuplicateLowResolutionModes as String:true] as CFDictionary }

    static func spec(_ m: CGDisplayMode) -> ResolutionSpec {
        ResolutionSpec(pointWidth:m.width,pointHeight:m.height,pixelWidth:m.pixelWidth,pixelHeight:m.pixelHeight,refreshRate:Int(m.refreshRate.rounded()))
    }
    static func live(_ m: CGDisplayMode) -> LiveMode { LiveMode(id:m.ioDisplayModeID,spec:spec(m),usable:m.isUsableForDesktopGUI()) }
    private static func all(_ display: CGDirectDisplayID) -> [CGDisplayMode] {
        (CGDisplayCopyAllDisplayModes(display,listOptions) as? [CGDisplayMode]) ?? []
    }

    /// Every public mode of the display (empty when it is gone).
    public static func modes(_ display: CGDirectDisplayID) -> [LiveMode] { all(display).map(live) }
    public static func current(_ display: CGDirectDisplayID) -> LiveMode? { CGDisplayCopyDisplayMode(display).map(live) }

    public struct Outcome: Sendable {
        public var error: CGError?
        public var attempts: Int
        public var ok: Bool { error == nil }
    }

    /// One transaction switching `display` to `mode`. The mode is looked up again right before the switch (by its number
    /// and its sizes, so a stale number never picks another resolution). Transient refusals are retried a few times.
    public static func apply(_ mode: LiveMode,display: CGDirectDisplayID,scope: DisplayArrangementIO.Scope,attempts: Int = 3) -> Outcome {
        var last: CGError = .failure
        for attempt in 1...max(1,attempts) {
            let e=transaction(mode,display:display,option:scope.cgOption)
            if e == .success { return Outcome(error:nil,attempts:attempt) }
            last=e
            guard e == .failure || e == .cannotComplete,attempt<attempts else { return Outcome(error:e,attempts:attempt) }
            usleep(useconds_t(250_000*attempt))
        }
        return Outcome(error:last,attempts:attempts)
    }

    private static func transaction(_ mode: LiveMode,display: CGDirectDisplayID,option: CGConfigureOption) -> CGError {
        guard let cg=all(display).first(where:{ $0.ioDisplayModeID==mode.id && spec($0)==mode.spec }) else { return .illegalArgument }
        var ref: CGDisplayConfigRef?
        let begin=CGBeginDisplayConfiguration(&ref)
        guard begin == .success,let config=ref else { return begin }
        let e=CGConfigureDisplayWithDisplayMode(config,display,cg,nil)
        // A configuration that is not completed must be cancelled, or WindowServer keeps the transaction.
        if e != .success { CGCancelDisplayConfiguration(config); return e }
        return CGCompleteDisplayConfiguration(config,option)
    }
}

extension DisplayArrangementIO.Scope {
    var cgOption: CGConfigureOption {
        switch self { case .appOnly: return .forAppOnly; case .session: return .forSession; case .permanent: return .permanently }
    }
}
