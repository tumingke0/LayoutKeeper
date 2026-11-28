// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation
import LayoutCore

/// Refs for the displays connected now.
public enum DisplayRefReader {
    public static func assignment(_ live: [LiveDisplay]=DisplayArrangementIO.live()) -> DisplayRefAssignment {
        DisplayRefs.assign(live.map(\.refInput))
    }
    /// Live displays with `key` replaced by the ref string (the plain key for every monitor without a twin), and
    /// which of them can't be told apart.
    public static func live() -> (displays: [LiveDisplay],assignment: DisplayRefAssignment) {
        let raw=DisplayArrangementIO.live(), a=assignment(raw)
        return (raw.map{ var d=$0; if let r=a.ref(d.uuid) { d.key=r.string }; return d },a)
    }
}
