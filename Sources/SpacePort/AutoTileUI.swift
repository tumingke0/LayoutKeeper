// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LayoutCore
import MacAdapters

/// 「自动整理」. Off for every screen by default; with no screen on, nothing is watched, read or moved.
/// When on, Accessibility notifications (window opened, closed, minimized, back from the Dock, moved, resized) start a
/// pass after a short quiet time, and a slow timer checks again in case a notification was missed.
final class AutoTileController: ObservableObject {
    private weak var model: Model?
    @Published private(set) var settings: AutoTileSettings
    /// 「暂停自动整理」 (not kept across launches).
    @Published private(set) var userPaused=false
    private let queue=DispatchQueue(label:"LayoutKeeper.autotile",qos:.userInitiated)
    private let mover: AXWindows={ let w=AXWindows(spaces:ReadOnlySpaces()); w.remoteSearchTotal=0.5; w.remoteSearchPerApp=0.2; w.writesApproved=true; return w }()
    private lazy var placer=WindowPlacer(windows:mover)
    private let events=AXWindowEvents()
    /// Stable window order per screen and desktop ("ref|spaceID").
    private var orders: [String:[String]]=[:]
    private var placements: [String:[AutoTilePlanner.Placement]]=[:]
    /// Windows that would not take their cell (minimum size, refused a move): left alone while they exist.
    private var skipped=Set<String>()
    /// Screens/desktops already told 「窗口太多」 (until they fit again).
    private var warnedTooMany=Set<String>()
    private var hold=AutoTileHold()
    private var asleep=false
    private var screensChangedAt: Date?
    private var running=false
    /// A pass is moving windows right now (other window features wait).
    var isPlacing: Bool { running }
    private var rerun=false
    private var lastEnd: Date?
    private var ignoreMovesUntil=Date.distantPast
    private var pending: DispatchWorkItem?
    private var recheck: Timer?
    private var resumeTimer: Timer?
    private var dragTimer: Timer?
    private var dragToken: String?
    private var observers=[(NotificationCenter,NSObjectProtocol)]()
    private var watching=false
    private var lastPauseLogged: String?

    static let quiet: TimeInterval=0.5
    static let ownMoveQuiet: TimeInterval=1.0
    static let recheckInterval: TimeInterval=20
    static let settle: TimeInterval=3

    init(model: Model) {
        self.model=model
        settings=RenderMode.snapshot ? AutoTileSettings() : (Prefs.load(AutoTileSettings.self,key:AutoTileSettings.preferenceKey) ?? AutoTileSettings())
    }

    /// Placing windows now or moments ago. Window memory stays out meanwhile (it would record cells as user moves).
    var isActive: Bool { settings.anyOn && (running || (lastEnd.map{ Date().timeIntervalSince($0)<Self.settle } ?? false)) }

    func start() { syncWatching() }

    // MARK: Settings

    func setScreen(_ ref: String,on: Bool) {
        let wasOn=settings.anyOn
        settings.set(ref,on:on); save()
        if wasOn != settings.anyOn { model?.reapplyHotkeys?() }
        if !on { orders=orders.filter{ !$0.key.hasPrefix(ref+"|") }; placements=placements.filter{ !$0.key.hasPrefix(ref+"|") } }
        model?.logRestore("autotile: \(RestoreLog.key(ref)) \(on ? "on" : "off")")
        syncWatching()
        if on { userPaused=false; hold.release(); schedule(after:0.1) }
    }
    func exclude(_ bundleID: String) { settings.exclude(bundleID); save(); schedule(after:0.1) }
    func include(_ bundleID: String) { settings.include(bundleID); save(); schedule(after:0.1) }
    private func save() { Prefs.save(settings,key:AutoTileSettings.preferenceKey) }

    private var testMode: Bool { RenderMode.snapshot || model?.layoutStorageOverride != nil || model?.emptyWindowTrial != nil }

    private func syncWatching() {
        if settings.anyOn && !testMode { startWatching() } else { stopWatching() }
    }
    private func startWatching() {
        guard !watching else { return }
        watching=true
        events.onEvent={ [weak self] kind,token in self?.event(kind,token) }
        events.start()
        let ws=NSWorkspace.shared.notificationCenter
        func on(_ c: NotificationCenter,_ name: Notification.Name,_ f: @escaping () -> Void) { observers.append((c,c.addObserver(forName:name,object:nil,queue:.main) { _ in f() })) }
        on(ws,NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in self?.schedule(after:0.6) }
        on(ws,NSWorkspace.willSleepNotification) { [weak self] in self?.asleep=true }
        on(ws,NSWorkspace.screensDidSleepNotification) { [weak self] in self?.asleep=true }
        on(ws,NSWorkspace.didWakeNotification) { [weak self] in self?.woke() }
        on(ws,NSWorkspace.screensDidWakeNotification) { [weak self] in self?.woke() }
        on(DistributedNotificationCenter.default(),Notification.Name("com.apple.screenIsUnlocked")) { [weak self] in self?.schedule(after:Self.settle) }
        on(NotificationCenter.default,NSApplication.didChangeScreenParametersNotification) { [weak self] in self?.screensChanged() }
        let t=Timer(timeInterval:Self.recheckInterval,repeats:true) { [weak self] _ in self?.tick() }
        t.tolerance=5; recheck=t; RunLoop.main.add(t,forMode:.common)
        updateHold()
        model?.logRestore("autotile: watching \(settings.screens.count) screen(s)")
    }
    private func stopWatching() {
        guard watching else { return }
        watching=false
        events.stop()
        for (c,o) in observers { c.removeObserver(o) }
        observers=[]
        recheck?.invalidate(); recheck=nil; resumeTimer?.invalidate(); resumeTimer=nil; dragTimer?.invalidate(); dragTimer=nil
        pending?.cancel(); pending=nil
        orders=[:]; placements=[:]; skipped=[]; warnedTooMany=[]
        model?.logRestore("autotile: stopped")
    }

    // MARK: Triggers

    private func event(_ kind: AXWindowEvents.Kind,_ token: String?) {
        switch kind {
        case .moved,.resized:
            if Date()<ignoreMovesUntil || running { return }
            if NSEvent.pressedMouseButtons & 1 != 0 { dragging(token) } else { schedule(after:Self.quiet) }
        case .destroyed:
            if let token { skipped.remove(token) }
            schedule(after:Self.quiet)
        default: schedule(after:Self.quiet)
        }
    }
    private func woke() { asleep=false; screensChangedAt=Date(); schedule(after:Self.settle) }
    private func screensChanged() { screensChangedAt=Date(); updateHold(); schedule(after:Self.settle+0.2) }
    private func tick() {
        updateHold()
        if !events.running,model?.trusted == true { events.start() }
        schedule(after:0)
    }
    private func updateHold() {
        // External screens only: closing the lid is not a screen going away.
        let count=DisplayArrangementIO.live().filter{ !$0.mirrored && $0.key != "builtin" }.count
        let was=hold.held
        hold.update(screenCount:count,attachRunning:model?.attachInProgress() ?? false)
        if was != hold.held { model?.logRestore("autotile: \(hold.held ? "held (a screen went away)" : "hold released")"); if !hold.held { schedule(after:Self.settle) } }
    }
    /// The user is dragging or resizing a window: wait until the mouse button is up, then decide (swap or back to its cell).
    private func dragging(_ token: String?) {
        if let token { dragToken=token }
        guard dragTimer == nil else { return }
        let t=Timer(timeInterval:0.15,repeats:true) { [weak self] timer in
            guard let self,NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate(); self.dragTimer=nil
            let dropped=self.dragToken; self.dragToken=nil
            self.pending?.cancel(); self.pending=nil
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { self.pass(reason:"drop",drop:dropped) }
        }
        dragTimer=t; RunLoop.main.add(t,forMode:.common)
    }
    private func schedule(after delay: TimeInterval) {
        guard watching,dragTimer == nil else { return }
        pending?.cancel()
        let item=DispatchWorkItem { [weak self] in self?.pending=nil; self?.pass(reason:"event") }
        pending=item
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:item)
    }

    // MARK: Pause

    func pauseReason() -> String? {
        guard let model else { return "no model" }
        var c=AutoTileGate.Conditions()
        c.settingsOn=settings.anyOn && !testMode
        c.userPaused=userPaused; c.trusted=model.trusted; c.locked=LiveRecorder.screenLocked(); c.asleep=asleep
        c.otherFeature=otherFeature(model)
        return AutoTileGate.pauseReason(c)
    }
    private func otherFeature(_ m: Model) -> String? {
        if m.attachInProgress() { return "attach session" }
        if m.tidy.isActive { return "tidy screen" }
        if m.scenes.isActive { return "scene" }
        if m.relaunch.isPlacing { return "reopen restore" }
        if m.busy || m.showingQuickRestore || m.autoSpaces.running { return "busy" }
        if m.ownArrangementChange() { return "display change" }
        if m.resolution.busyReason() != nil { return "resolution switch" }
        if let at=screensChangedAt,Date().timeIntervalSince(at)<Self.settle { return "screens changed" }
        return nil
    }
    /// Checks every 2 s (no window reads) until the pause is over, then runs the pass that was waiting.
    private func waitForResume() {
        guard resumeTimer == nil else { return }
        let t=Timer(timeInterval:2,repeats:true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            guard self.watching else { timer.invalidate(); self.resumeTimer=nil; return }
            self.updateHold()
            guard self.pauseReason() == nil else { return }
            timer.invalidate(); self.resumeTimer=nil
            self.pass(reason:"after pause")
        }
        t.tolerance=0.5; resumeTimer=t; RunLoop.main.add(t,forMode:.common)
    }

    // MARK: Pass

    private struct Target { var ref: String; var token: String }
    private func targets() -> [Target] {
        let (live,refs)=DisplayRefReader.live()
        let shown=live.filter{ !$0.mirrored }
        let on=AutoTileGate.screens(settings,connected:shown.map{ (ref:$0.key,ambiguous:refs.isAmbiguous($0.uuid)) },held:hold.held)
        return shown.filter{ on.contains($0.key) }.map{ Target(ref:$0.key,token:$0.uuid) }
    }
    private struct ScreenResult {
        var key: String; var order: [String]; var placements: [AutoTilePlanner.Placement]
        var tooMany: Int?; var moved=0; var failed: Set<String>=[]
        /// Every window the scan saw (to forget skipped windows that are gone).
        var seen: Set<String>=[]
    }

    private func pass(reason: String,drop: String? = nil) {
        guard watching else { return }
        if running { rerun=true; return }
        if let why=pauseReason() {
            if why != lastPauseLogged { model?.logRestore("autotile: paused (\(why))"); lastPauseLogged=why }
            if why != "off" && why != "paused" { waitForResume() }
            return
        }
        lastPauseLogged=nil
        let targets=targets()
        guard !targets.isEmpty else { return }
        running=true
        let settings=self.settings, orders=self.orders, placements=self.placements, skipped=self.skipped
        queue.async { [weak self] in
            guard let self else { return }
            let results=targets.compactMap{ self.tile($0,settings:settings,orders:orders,placements:placements,skipped:skipped,drop:drop) }
            DispatchQueue.main.async { self.finish(results,reason:reason) }
        }
    }

    /// One screen (background queue).
    private func tile(_ t: Target,settings: AutoTileSettings,orders: [String:[String]],placements: [String:[AutoTilePlanner.Placement]],skipped: Set<String>,drop: String?) -> ScreenResult? {
        guard let snapshot=try? mover.scan(selectedDisplayToken:t.token,inspectionBudget:3),
              let display=snapshot.displays.first(where:{ $0.token.uppercased()==t.token.uppercased() }),
              let space=snapshot.spaces.first(where:{ $0.displayToken.uppercased()==t.token.uppercased() && $0.active && $0.kind == .ordinary }) else { return nil }
        let key="\(t.ref)|\(space.id)"
        var windows=AutoTilePlanner.candidates(snapshot.windows,activeSpace:space.id,settings:settings,skipped:skipped)
        var order=AutoTilePlanner.updatedOrder(orders[key] ?? [],windows:windows,area:display.visible)
        if let drop,let w=windows.first(where:{ $0.token==drop }),let last=placements[key],
           let swapped=AutoTilePlanner.drop(order,token:drop,frame:w.frame,placements:last) { order=swapped }
        var result=ScreenResult(key:key,order:order,placements:[])
        result.seen=Set(snapshot.windows.map(\.token))
        for round in 0..<2 {
            switch AutoTilePlanner.plan(order:order,windows:windows,area:display.visible) {
            case .nothing: return result
            case .tooMany(let n): result.tooMany=n; return result
            case .layout(let all):
                result.placements=all
                var failedNow=Set<String>()
                for m in AutoTilePlanner.moves(all,windows:windows) {
                    guard let w=windows.first(where:{ $0.token==m.token }) else { continue }
                    switch placer.place(w,to:m.frame) {
                    case .placed: result.moved+=1
                    case .alreadyThere,.userMoved: break
                    case .failed:
                        failedNow.insert(w.token)
                        if let fresh=try? mover.readWindow(token:w.token) { _=placer.place(fresh,to:w.frame) }
                    }
                }
                guard !failedNow.isEmpty,round == 0 else { return result }
                // Lay the rest out again without the windows that would not fit.
                result.failed.formUnion(failedNow)
                windows.removeAll{ failedNow.contains($0.token) }
                order.removeAll{ failedNow.contains($0) }
                result.order=order
            }
        }
        return result
    }

    private func finish(_ results: [ScreenResult],reason: String) {
        running=false; lastEnd=Date(); ignoreMovesUntil=Date().addingTimeInterval(Self.ownMoveQuiet)
        let seen=results.reduce(into:Set<String>()){ $0.formUnion($1.seen) }
        skipped=skipped.intersection(seen)
        for r in results {
            orders[r.key]=r.order; placements[r.key]=r.placements
            skipped.formUnion(r.failed)
            if let n=r.tooMany {
                if !warnedTooMany.contains(r.key) {
                    warnedTooMany.insert(r.key)
                    model?.notify?(UserNotice(title:lk("窗口太多，自动整理先不动"),detail:lk("这块屏幕上有 %@ 个窗口，格子太小。关掉几个就会继续。","\(n)"),duration:6))
                }
            } else { warnedTooMany.remove(r.key) }
            if r.moved>0 || !r.failed.isEmpty || r.tooMany != nil {
                model?.logRestore("autotile: \(reason) \(r.key.split(separator:"|").first.map(String.init) ?? "") windows=\(r.order.count) moved=\(r.moved) notFit=\(r.failed.count)\(r.tooMany.map{ " tooMany=\($0)" } ?? "")")
            }
        }
        if rerun { rerun=false; schedule(after:Self.quiet) }
    }

    // MARK: Hotkeys

    private func say(_ title: String,detail: String? = nil) { model?.notify?(UserNotice(title:title,detail:detail,duration:3)) }
    private func focusedEntry() -> (key: String,token: String)? {
        guard let token=AXWindowEvents.focusedWindowToken() else { return nil }
        if let key=placements.first(where:{ $0.value.contains{ $0.token==token } })?.key { return (key,token) }
        return nil
    }
    private func reorder(_ change: ([String],String) -> [String]?) {
        guard settings.anyOn else { say(lk("还没有打开自动整理")); return }
        if userPaused { say(lk("自动整理已暂停")); return }
        guard let (key,token)=focusedEntry() else { say(lk("当前窗口不在自动整理里")); return }
        guard let order=orders[key],let changed=change(order,token) else { return }
        orders[key]=changed
        pending?.cancel(); pending=nil
        pass(reason:"hotkey")
    }
    func swapWithNext() { reorder{ AutoTilePlanner.swapWithNext($0,token:$1) } }
    func promote() { reorder{ AutoTilePlanner.promote($0,token:$1) } }
    func togglePause() {
        guard settings.anyOn else { say(lk("还没有打开自动整理")); return }
        if hold.held && !userPaused { hold.release(); say(lk("已继续自动整理")); schedule(after:0.1); return }
        userPaused.toggle()
        model?.logRestore("autotile: \(userPaused ? "paused" : "resumed") by user")
        if userPaused { say(lk("已暂停自动整理")) }
        else { hold.release(); say(lk("已继续自动整理")); schedule(after:0.1) }
    }

    // MARK: Menu

    struct ScreenEntry { var ref: String; var name: String; var ambiguous: Bool }
    /// Connected screens, left to right (the menu's order).
    func connectedScreens() -> [ScreenEntry] {
        let (live,refs)=DisplayRefReader.live()
        var names=[String:String]()
        for screen in NSScreen.screens {
            guard let n=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid=CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue(),let s=CFUUIDCreateString(nil,uuid) as String? else { continue }
            names[s.uppercased()]=CGDisplayIsBuiltin(n.uint32Value) != 0 ? lk("内置屏") : screen.localizedName
        }
        return live.filter{ !$0.mirrored }.sorted{ ($0.x,$0.y,$0.uuid)<($1.x,$1.y,$1.uuid) }.map { d in
            let base=names[d.uuid.uppercased()] ?? lk("外接屏")
            return ScreenEntry(ref:d.key,name:refs.labels[d.uuid.uppercased()]?.name(base) ?? base,ambiguous:refs.isAmbiguous(d.uuid))
        }
    }
    func menu(hotkeys: HotkeySettings) -> AutoTileMenu {
        AutoTileMenu(screens:connectedScreens().map{ AutoTileMenu.Screen(name:$0.name,on:settings.isOn($0.ref),blocked:$0.ambiguous ? lk("同型号的屏分不清，不能自动整理") : nil) },
                     paused:userPaused || hold.held,hotkeys:hotkeys)
    }
    func menuAction(_ id: String) {
        if id == AutoTileMenu.pauseID { togglePause(); return }
        guard id.hasPrefix(AutoTileMenu.screenPrefix),let i=Int(id.dropFirst(AutoTileMenu.screenPrefix.count)) else { return }
        let screens=connectedScreens()
        guard screens.indices.contains(i),!screens[i].ambiguous else { return }
        setScreen(screens[i].ref,on:!settings.isOn(screens[i].ref))
    }
}

struct AutoTileSettingsSection: View {
    @ObservedObject var controller: AutoTileController
    @State private var screens: [AutoTileController.ScreenEntry]=[]
    var body: some View {
        Section(lk("自动整理")) {
            ForEach(screens,id:\.ref) { s in
                Toggle(s.name,isOn:Binding(get:{ controller.settings.isOn(s.ref) },set:{ controller.setScreen(s.ref,on:$0) })).disabled(s.ambiguous)
            }
            ForEach(controller.settings.screens.filter{ ref in !screens.contains{ $0.ref==ref } },id:\.self) { ref in
                HStack {
                    Text(lk("未连接的屏幕")).foregroundStyle(.secondary)
                    Spacer()
                    Button(lk("关闭")) { controller.setScreen(ref,on:false) }.controlSize(.small)
                }
            }
            Text(lk("打开后，这块屏幕当前桌面上有窗口打开、关闭、最小化或还原时，会按「整理当前屏幕」的排法重新排。把窗口拖到另一个窗口上，两个会互换位置。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text(lk("不参与自动整理的 App"))
                Spacer()
                Button(lk("添加…")) { addApp() }.controlSize(.small)
            }
            ForEach(controller.settings.excludedApps,id:\.self) { id in
                HStack {
                    Text(Self.appName(id)).lineLimit(1)
                    Spacer()
                    Button(lk("移除")) { controller.include(id) }.controlSize(.small)
                }
            }
        }
        .onAppear { screens=controller.connectedScreens() }
    }
    static func appName(_ bundleID: String) -> String {
        guard let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath:url.path).replacingOccurrences(of:".app",with:"")
    }
    private func addApp() {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.application]; panel.allowsMultipleSelection=true
        panel.directoryURL=URL(fileURLWithPath:"/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { if let id=Bundle(url:url)?.bundleIdentifier { controller.exclude(id) } }
    }
}
