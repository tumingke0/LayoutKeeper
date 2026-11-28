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
        if model.busy || model.showingQuickRestore || model.autoSpaces.running { return "busy" }
        if model.ownArrangementChange() { return "display change" }
        if model.resolution.busyReason() != nil { return "resolution switch" }
        if LiveRecorder.screenLocked() { return "screen locked" }
        return nil
    }

    // MARK: Record

    static func displays() -> [DisplayBounds] {
        DisplayArrangementIO.live().filter{ !$0.mirrored }.map{ DisplayBounds(key:$0.key,frame:Rect(Double($0.x),Double($0.y),Double($0.width),Double($0.height))) }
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
        if f.prune(now:Date())>0 { dirty.insert(set) }
        files[set]=f
        return f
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

    // MARK: Watch launches (put windows back): next step

    func isPending(_ pid: pid_t) -> Bool { false }
    private func startWatching() {}
    private func stopWatching() {}
}

/// Settings → 通用 → 应用重开.
struct RelaunchSettingsSection: View {
    @ObservedObject var controller: RelaunchRestore
    var body: some View {
        Section(lk("应用重开")) {
            Toggle(lk("应用重新打开后，窗口回到原来的位置"),isOn:$controller.enabled)
            Text(lk("这一版只记录窗口位置，还不会移动窗口。记录只存在这台 Mac 上。"))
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
