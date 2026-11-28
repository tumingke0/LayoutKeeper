// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import SwiftUI
import LayoutCore
import MacAdapters

/// 「应用重开后窗口回原位」. Off by default. While on, it remembers where each app's windows are (on every screen):
/// the app you leave is read when you switch away from it, and the app in front every 30 s. Only that one app is read,
/// on a background queue with its own reader. Nothing is recorded while windows are being moved by LayoutKeeper
/// (restore, display changes) or right after an app started.
final class RelaunchRestore: ObservableObject {
    static let frontInterval: TimeInterval=30
    static let deactivateDelay: TimeInterval=0.5
    static let writeDelay: TimeInterval=5
    private weak var model: Model?
    @Published var enabled=Prefs.store?.bool(forKey:Prefs.relaunchRestoreKey) ?? false {
        didSet { Prefs.store?.set(enabled,forKey:Prefs.relaunchRestoreKey); enabled ? start() : stop(); model?.logRestore("relaunch: \(enabled ? "on" : "off")") }
    }
    /// Apps remembered for the screens connected now (Settings).
    @Published private(set) var rememberedApps=0
    private let queue=DispatchQueue(label:"LayoutKeeper.window-memory",qos:.utility)
    /// Own reader: never shares state with restores, the live recorder or status checks.
    let reader: AXWindows={ let w=AXWindows(spaces:ReadOnlySpaces()); w.remoteSearchTotal=1; w.remoteSearchPerApp=0.5; return w }()
    private var timer: Timer?
    private var observers: [NSObjectProtocol]=[]
    private var files=[String:WindowMemoryFile]()
    private var dirty=Set<String>()
    private var writeWork: DispatchWorkItem?
    private var scanning=false

    init(model: Model) { self.model=model }

    func launch() { if enabled { start() }; refreshCount() }

    private func start() {
        guard timer == nil,!RenderMode.snapshot else { return }
        let t=Timer(timeInterval:Self.frontInterval,repeats:true) { [weak self] _ in
            if let app=NSWorkspace.shared.frontmostApplication { self?.record(app,reason:"front") }
        }
        t.tolerance=5; timer=t; RunLoop.main.add(t,forMode:.common)
        let nc=NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName:NSWorkspace.didDeactivateApplicationNotification,object:nil,queue:.main) { [weak self] n in
            guard let app=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            DispatchQueue.main.asyncAfter(deadline:.now()+Self.deactivateDelay) { self?.record(app,reason:"left") }
        })
        startWatching()
    }
    private func stop() {
        timer?.invalidate(); timer=nil
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        observers=[]
        stopWatching()
        flush()
    }

    /// Why nothing is read or moved right now (nil = go ahead).
    func pauseReason() -> String? {
        guard let model else { return "no model" }
        if !enabled { return "off" }
        if RenderMode.snapshot || model.layoutStorageOverride != nil || model.emptyWindowTrial != nil { return "test mode" }
        if !model.trusted { return "no permission" }
        if model.attachInProgress() { return "attach session" }
        if model.tidy.isActive { return "tidy screen" }
        if model.autoTile.isActive { return "auto tile" }
        if model.scenes.isActive { return "scene" }
        if model.busy || model.showingQuickRestore || model.autoSpaces.running { return "busy" }
        if model.ownArrangementChange() { return "display change" }
        if model.resolution.busyReason() != nil { return "resolution switch" }
        if LiveRecorder.screenLocked() { return "screen locked" }
        return nil
    }

    // MARK: Record

    static func displays() -> [DisplayBounds] {
        // 04-a: keyed by DisplayRef; twins told apart only by UUID get no screen-set key (nothing recorded or restored).
        let (live,refs)=DisplayRefReader.live()
        if live.contains(where:{ refs.isAmbiguous($0.uuid) && !$0.mirrored }) { return live.filter{ !$0.mirrored }.map{ DisplayBounds(key:"ambiguous",frame:Rect(Double($0.x),Double($0.y),Double($0.width),Double($0.height))) } }
        return live.filter{ !$0.mirrored }.map{ DisplayBounds(key:$0.key,frame:Rect(Double($0.x),Double($0.y),Double($0.width),Double($0.height))) }
    }
    static func screenSet(_ displays: [DisplayBounds]) -> String? { WindowMemory.screenSetKey(displays.map(\.key)) }

    func record(_ app: NSRunningApplication,reason: String) {
        guard !scanning,pauseReason() == nil,app.activationPolicy == .regular,!app.isTerminated,app.processIdentifier != getpid(),
              let bundle=app.bundleIdentifier,!isPending(app.processIdentifier) else { return }
        if let started=app.launchDate,Date().timeIntervalSince(started)<WindowMemory.launchQuiet { return }
        let displays=Self.displays()
        guard let set=Self.screenSet(displays) else { return }
        let pid=app.processIdentifier
        scanning=true
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot=try? self.reader.scan(onlyPID:pid,inspectionBudget:1.5)
            DispatchQueue.main.async {
                self.scanning=false
                // Screens or state changed meanwhile: what was read may be mid-move.
                guard let snapshot,self.pauseReason() == nil,!app.isTerminated,Self.screenSet(Self.displays()) == set else { return }
                let scanned=WindowMemory.memos(snapshot.windows.filter{ $0.selector.bundleID==bundle },displays:displays)
                guard !scanned.isEmpty else { return }
                var file=self.file(set)
                if !file.merge(scanned,at:Date()).isEmpty {
                    self.files[set]=file; self.dirty.insert(set); self.scheduleWrite()
                    self.model?.logRestore("relaunch: remembered \(bundle) windows=\(scanned[bundle]?.count ?? 0) set=\(RestoreLog.hash(set)) (\(reason))")
                }
            }
        }
    }

    // MARK: Storage (layouts folder/memory/<screen set>.json)

    static let decoder: JSONDecoder={ let d=JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private var directory: URL? { model?.layoutDirectory?.appendingPathComponent("memory",isDirectory:true) }
    private func url(_ set: String) -> URL? { directory?.appendingPathComponent("\(set).json") }
    func file(_ set: String) -> WindowMemoryFile {
        if let f=files[set] { return f }
        var f=WindowMemoryFile(screenSet:set)
        if let u=url(set),let data=try? Data(contentsOf:u),let loaded=try? Self.decoder.decode(WindowMemoryFile.self,from:data),loaded.screenSet==set { f=loaded }
        else if let old=migratedFile(for:set) { f=old; dirty.insert(set) }
        if f.prune(now:Date())>0 { dirty.insert(set) }
        files[set]=f
        return f
    }
    /// 04-a: a file written under an older screen-set key that migrates to `set` (same monitors, older naming).
    private func migratedFile(for set: String) -> WindowMemoryFile? {
        guard let dir=directory,let names=try? FileManager.default.contentsOfDirectory(atPath:dir.path) else { return nil }
        let live=DisplayRefReader.assignment()
        for name in names where name.hasSuffix(".json") {
            let stem=String(name.dropLast(5))
            guard stem != set,DisplayRefMigration.migrateSetKey(stem,live:live) == set,
                  let data=try? Data(contentsOf:dir.appendingPathComponent(name)),var f=try? Self.decoder.decode(WindowMemoryFile.self,from:data) else { continue }
            model?.logRestore("relaunch: memory file migrated to DisplayRef names")
            f.screenSet=set
            for (b,app) in f.apps { f.apps[b]?.windows=app.windows.map{ var w=$0; if case .rename(let n)=DisplayRefMigration.migrate(w.displayKey,live:live) { w.displayKey=n }; return w } }
            return f
        }
        return nil
    }
    private func scheduleWrite() {
        guard writeWork == nil else { return }
        let w=DispatchWorkItem { [weak self] in self?.flush() }
        writeWork=w; DispatchQueue.main.asyncAfter(deadline:.now()+Self.writeDelay,execute:w)
    }
    func flush() {
        writeWork?.cancel(); writeWork=nil
        for set in dirty {
            guard let f=files[set],let u=url(set) else { continue }
            do {
                try FileManager.default.createDirectory(at:u.deletingLastPathComponent(),withIntermediateDirectories:true)
                let enc=JSONEncoder(); enc.outputFormatting=[.sortedKeys]; enc.dateEncodingStrategy = .iso8601
                try enc.encode(f).write(to:u,options:.atomic)
            } catch { model?.logRestore("relaunch: write failed (\(String(describing:error).prefix(80)))") }
        }
        dirty=[]
        refreshCount()
    }
    func refreshCount() {
        guard !RenderMode.snapshot,let set=Self.screenSet(Self.displays()) else { rememberedApps=0; return }
        rememberedApps=file(set).apps.count
    }
    /// 「清除记录」: forget every remembered position (all screen combinations).
    func clear() {
        writeWork?.cancel(); writeWork=nil
        files=[:]; dirty=[]
        if let d=directory { try? FileManager.default.removeItem(at:d) }
        model?.logRestore("relaunch: memory cleared")
        refreshCount()
    }

    // MARK: Watch launches (put windows back)

    static let pollInterval: TimeInterval=0.5
    static let pollLimit: TimeInterval=15
    /// One reopened app being put back. Handled once per process: later windows and later changes are the user's.
    private struct Job {
        var app: NSRunningApplication; var bundle: String; var set: String; var memos: [WindowMemo]
        var started=Date(); var firstSeen=[String:Rect](); var lastTokens=[String]()
        var lastFrames=[String:Rect](); var stableRounds=0
    }
    private var jobs=[pid_t:Job]()
    /// Putting windows of a reopened app back right now (自动整理 waits).
    var isPlacing: Bool { !jobs.isEmpty }
    private var handled=Set<pid_t>()
    private var storm=LaunchStorm()
    private var launchObserver: NSObjectProtocol?
    /// Own reader that may write. Used only on `queue`, only for windows of the app being put back.
    private let mover: AXWindows={ let w=AXWindows(spaces:ReadOnlySpaces()); w.remoteSearchTotal=1; w.remoteSearchPerApp=0.5; w.writesApproved=true; return w }()
    private lazy var placer=WindowPlacer(windows:mover)

    func isPending(_ pid: pid_t) -> Bool { jobs[pid] != nil }
    private func startWatching() {
        guard launchObserver == nil else { return }
        launchObserver=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didLaunchApplicationNotification,object:nil,queue:.main) { [weak self] n in
            guard let app=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.launched(app)
        }
    }
    private func stopWatching() {
        if let o=launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        launchObserver=nil; jobs=[:]
    }

    private func launched(_ app: NSRunningApplication) {
        let now=Date()
        let inStorm=storm.note(at:now)
        guard app.activationPolicy == .regular,app.processIdentifier != getpid(),let bundle=app.bundleIdentifier else { return }
        let pid=app.processIdentifier
        handled=handled.filter{ NSRunningApplication(processIdentifier:$0) != nil }
        guard !handled.contains(pid),jobs[pid] == nil else { return }
        handled.insert(pid)
        let skip: String?
        if inStorm { skip="many apps opening at once" }
        else if LaunchStorm.justBooted(uptime:ProcessInfo.processInfo.systemUptime) { skip="Mac just started" }
        else { skip=pauseReason() }
        let displays=Self.displays()
        guard let set=Self.screenSet(displays),let memos=file(set).apps[bundle]?.windows,!memos.isEmpty else { return }
        if let skip { model?.logRestore("relaunch: \(bundle) not put back (\(skip))"); return }
        jobs[pid]=Job(app:app,bundle:bundle,set:set,memos:memos)
        model?.logRestore("relaunch: \(bundle) reopened, \(memos.count) remembered window(s)")
        DispatchQueue.main.asyncAfter(deadline:.now()+Self.pollInterval) { [weak self] in self?.poll(pid) }
    }

    private func give(up pid: pid_t,_ why: String) {
        guard let job=jobs.removeValue(forKey:pid) else { return }
        model?.logRestore("relaunch: \(job.bundle) not put back (\(why))")
    }

    /// Reads the app's windows every 0.5 s until two readings agree (same windows, same frames), then puts back the
    /// ones it can pair. Gives up after 15 s, or as soon as anything else starts moving windows.
    private func poll(_ pid: pid_t) {
        guard let job=jobs[pid] else { return }
        if job.app.isTerminated { give(up:pid,"app quit"); return }
        if let why=pauseReason() { give(up:pid,why); return }
        if Self.screenSet(Self.displays()) != job.set { give(up:pid,"screens changed"); return }
        let bundle=job.bundle
        queue.async { [weak self] in
            guard let self else { return }
            let windows=(try? self.mover.scan(onlyPID:pid,inspectionBudget:1))?.windows.filter{ $0.selector.bundleID==bundle && $0.ordinary && !$0.minimized && !$0.fullScreen } ?? []
            DispatchQueue.main.async { self.read(pid,windows) }
        }
    }
    private func read(_ pid: pid_t,_ windows: [ObservedWindow]) {
        guard var job=jobs[pid] else { return }
        let timedOut=Date().timeIntervalSince(job.started)>=Self.pollLimit
        for w in windows where job.firstSeen[w.token] == nil { job.firstSeen[w.token]=w.frame }
        let tokens=windows.map(\.token).sorted()
        let frames=Dictionary(windows.map{ ($0.token,$0.frame) },uniquingKeysWith:{ a,_ in a })
        let same = !windows.isEmpty && tokens == job.lastTokens && frames.allSatisfy{ t,f in job.lastFrames[t].map{ $0.near(f,tolerance:1) } ?? false }
        job.stableRounds=same ? job.stableRounds+1 : 0
        job.lastTokens=tokens; job.lastFrames=frames
        jobs[pid]=job
        let mouseDown=NSEvent.pressedMouseButtons != 0
        guard (job.stableRounds>=1 && !mouseDown) || timedOut else {
            DispatchQueue.main.asyncAfter(deadline:.now()+Self.pollInterval) { [weak self] in self?.poll(pid) }
            return
        }
        if windows.isEmpty { give(up:pid,"no window appeared"); return }
        if mouseDown { give(up:pid,"mouse button held"); return }
        if let why=pauseReason() { give(up:pid,why); return }
        let displays=Self.displays()
        guard Self.screenSet(displays) == job.set else { give(up:pid,"screens changed"); return }
        let plan=RelaunchPlan.plan(memos:job.memos,windows:windows,displays:displays,firstSeen:job.firstSeen)
        for s in plan.skips { model?.logRestore("relaunch: \(job.bundle) window left alone (\(s.reason))") }
        guard !plan.moves.isEmpty else { jobs[pid]=nil; return }
        let moves=plan.moves
        queue.async { [weak self] in
            guard let self else { return }
            var results=[PlacementCheck.Verdict]()
            for m in moves { results.append(self.placer.place(m.window,to:m.target)) }
            DispatchQueue.main.async {
                guard let job=self.jobs.removeValue(forKey:pid) else { return }
                for r in results { self.model?.logRestore("relaunch: \(job.bundle) window \(Self.describe(r))") }
            }
        }
    }
    static func describe(_ v: PlacementCheck.Verdict) -> String {
        switch v {
        case .alreadyThere: return "already in place"
        case .placed: return "put back"
        case .userMoved: return "left alone (moved by user)"
        case .failed(let why): return "not put back (\(why))"
        }
    }
}

/// Settings → 通用 → 应用重开.
struct RelaunchSettingsSection: View {
    @ObservedObject var controller: RelaunchRestore
    var body: some View {
        Section(lk("应用重开")) {
            Toggle(lk("应用重新打开后，窗口回到原来的位置"),isOn:$controller.enabled)
            Text(lk("退出应用再打开时，把窗口放回原来的位置。已经在原位、或你刚拖过的窗口不会动。接屏恢复、切换分辨率、开机时不处理。记录只存在这台 Mac 上。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Text(lk("已记住 %@ 个应用的窗口位置","\(controller.rememberedApps)")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(lk("清除记录")) { controller.clear() }.controlSize(.small).disabled(controller.rememberedApps == 0)
            }
        }
        .onAppear { controller.refreshCount() }
    }
}
