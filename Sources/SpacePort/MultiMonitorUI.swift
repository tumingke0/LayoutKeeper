// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import LayoutCore
import MacAdapters

/// 04-b: 「多块外接屏（测试）」. With it off everything acts as before (one external monitor or nothing).
extension Model {
    /// The screen the menu bar, hotkeys and main window act on. Beta off: the one external monitor, else nil (unchanged).
    var currentExternalMonitor: ConnectedMonitor? {
        MonitorFocus.pick(Self.focusCandidates(externalMonitors),enabled:MultiMonitorBeta.enabled,focusedKey:focusedMonitorKey).map{ externalMonitors[$0] }
    }
    /// The old rule, for flows that still handle one external monitor only (reconnect, live record, self test, diagnostics).
    var singleExternalMonitor: ConnectedMonitor? { externalMonitors.count==1 ? externalMonitors[0] : nil }
    var multiMonitorActive: Bool { MultiMonitorBeta.enabled && externalMonitors.count>1 }
    static func focusCandidates(_ list: [ConnectedMonitor]) -> [MonitorFocus.Candidate] {
        list.map { MonitorFocus.Candidate(key:$0.identity.key,token:$0.runtimeDisplayToken,x:$0.originX,twin:$0.ref.twin != nil || $0.refAmbiguous) }
    }
    func stillConnected(_ key: String,token: String,current: [ConnectedMonitor]) -> Bool {
        MonitorFocus.stillConnected(current.map{ (key:$0.identity.key,token:$0.runtimeDisplayToken) },key:key,token:token,enabled:MultiMonitorBeta.enabled)
    }
    /// Message when no external monitor can be acted on.
    var noMonitorMessage: String {
        MonitorFocus.blocker(count:externalMonitors.count,picked:false,enabled:MultiMonitorBeta.enabled) ?? lk("未连接外接屏")
    }
    func monitorName(_ m: ConnectedMonitor) -> String {
        let base=monitorPreferences.displayName(m.identity)
        return m.twinLabel?.name(base) ?? base
    }
    func monitorFocusMenu() -> MonitorFocusMenu? {
        guard multiMonitorActive else { return nil }
        let current=currentExternalMonitor?.runtimeDisplayToken
        let ordered=externalMonitors.sorted{ ($0.originX,$0.runtimeDisplayToken) < ($1.originX,$1.runtimeDisplayToken) }
        return MonitorFocusMenu(entries:ordered.map { m in
            let twin=m.ref.twin != nil || m.refAmbiguous
            return MonitorFocusMenu.Entry(name:monitorName(m),active:m.runtimeDisplayToken==current,blocked:twin ? lk("同型号的屏这一版还不能分别保存布局") : nil)
        })
    }
    /// Menu 「当前外接屏」 → entry i (same order as monitorFocusMenu()).
    func focusMonitor(at i: Int) {
        guard multiMonitorActive,!busy else { return }
        let ordered=externalMonitors.sorted{ ($0.originX,$0.runtimeDisplayToken) < ($1.originX,$1.runtimeDisplayToken) }
        guard ordered.indices.contains(i),ordered[i].ref.twin == nil,!ordered[i].refAmbiguous else { return }
        focus(ordered[i].identity.key)
    }
    func focus(_ key: String) {
        focusedMonitorKey=key; selectedScreenKey=key; previewVersion=nil; previewRecord=nil
        quickPlan=nil; actionNote=nil
        refreshExternalMonitor()
        logRestore("focus: external monitor \(RestoreLog.key(key))")
    }
    /// Is `key` a connected monitor the beta can switch to (not the focused one already)?
    func canFocus(_ key: String) -> Bool {
        guard multiMonitorActive,key != currentExternalMonitor?.identity.key else { return false }
        return externalMonitors.contains{ $0.identity.key==key && $0.ref.twin == nil && !$0.refAmbiguous }
    }
    func setMultiMonitorBeta(_ on: Bool) {
        guard on != MultiMonitorBeta.enabled else { return }
        MultiMonitorBeta.enabled=on; multiMonitorBeta=on
        Prefs.store?.set(on,forKey:MultiMonitorBeta.preferenceKey)
        if !on { focusedMonitorKey=nil }
        logRestore("multi-monitor beta \(on ? "on" : "off")")
        refreshExternalMonitor()
    }
}
