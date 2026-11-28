// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import LayoutCore
import MacAdapters

/// 「整理当前屏幕」 and 「撤销整理」. Runs only when asked (menu or hotkey), once, on the screen under the mouse.
/// Windows are read and written on one background queue with its own reader; the Mac is not otherwise touched.
final class TidyController {
    private weak var model: Model?
    private let queue=DispatchQueue(label:"LayoutKeeper.tidy",qos:.userInitiated)
    private let mover: AXWindows={ let w=AXWindows(spaces:ReadOnlySpaces()); w.remoteSearchTotal=0.5; w.remoteSearchPerApp=0.2; w.writesApproved=true; return w }()
    private lazy var placer=WindowPlacer(windows:mover)
    /// A tidy or undo is in progress.
    private(set) var running=false
    private var lastEnd: Date?
    /// The last tidy, for 「撤销整理」. Only one is kept.
    private(set) var record: TidyRecord?
    /// Reads taken just before or during a tidy would see windows halfway; other features wait this long after it.
    static let settle: TimeInterval=3

    init(model: Model) { self.model=model }

    /// Running, or finished moments ago. Window memory and reopen restore stay out while this is true.
    var isActive: Bool { running || (lastEnd.map{ Date().timeIntervalSince($0)<Self.settle } ?? false) }
    var canUndo: Bool { record != nil }

    func blockReason() -> String? {
        guard let model else { return nil }
        if !model.trusted { return lk("需要辅助功能权限") }
        if running || model.autoTile.isPlacing || model.busy || model.showingQuickRestore || model.autoSpaces.running || model.scenes.isActive || model.ownArrangementChange() || model.resolution.busyReason() != nil { return lk("正在处理上一个操作") }
        if model.attachInProgress() { return lk("正在恢复窗口，稍后再试") }
        return nil
    }

    // MARK: Screen under the mouse

    /// The screen the mouse is on, as the display token `Snapshot.displays` uses.
    private static func screenUnderMouse() -> String? {
        let point=NSEvent.mouseLocation
        let screen=NSScreen.screens.first{ NSMouseInRect(point,$0.frame,false) } ?? NSScreen.main
        guard let id=screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid=CGDisplayCreateUUIDFromDisplayID(id.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil,uuid) as String?
    }
    private func say(_ title: String,detail: String?=nil,undo: Bool=false) {
        let actions=undo ? [UserNotice.Action(.undoTidy){ [weak self] in self?.undo() }] : []
        model?.notify?(UserNotice(title:title,detail:detail,actions:actions,duration:undo ? 8 : 4))
    }
    private func finish() { running=false; lastEnd=Date() }

    // MARK: Tidy

    func tidy() {
        if let why=blockReason() { say(why); return }
        guard let token=Self.screenUnderMouse() else { say(lk("这块屏幕上没有可整理的窗口")); return }
        let set=WindowMemory.screenSetKey(RelaunchRestore.displays().map(\.key)) ?? "unknown"
        running=true
        model?.logRestore("tidy: start")
        queue.async { [weak self] in
            guard let self else { return }
            let result=self.runTidy(token:token,set:set)
            DispatchQueue.main.async { self.done(result) }
        }
    }

    private enum TidyResult {
        case none, tooMany, noPermission, failed(String)
        case done(record: TidyRecord?,tidied: Int,notFit: Int,userMoved: Int)
    }

    private func runTidy(token: String,set: String) -> TidyResult {
        let snapshot: Snapshot
        do { snapshot=try mover.scan(selectedDisplayToken:token,inspectionBudget:4) }
        catch LayoutError.permissionRequired { return .noPermission }
        catch { return .failed(String(describing:error).prefix(80).description) }
        guard let display=snapshot.displays.first(where:{ $0.token==token }),
              let space=snapshot.spaces.first(where:{ $0.displayToken==token && $0.active && $0.kind == .ordinary }) else { return .none }
        let windows=TidyLayout.candidates(snapshot.windows,activeSpace:space.id)
        guard !windows.isEmpty else { return .none }
        guard let slots=TidyLayout.slots(count:windows.count,in:display.visible) else { return .tooMany }
        var moves=[TidyRecord.Move](), tidied=0, notFit=0, userMoved=0
        for (w,slot) in TidyLayout.assign(windows,to:slots) {
            switch placer.place(w,to:slot) {
            case .alreadyThere: tidied+=1
            case .placed:
                tidied+=1
                moves.append(TidyRecord.Move(token:w.token,bundleID:w.selector.bundleID,startedAt:w.processStartedAt,original:w.frame,placed:slot))
            case .userMoved: userMoved+=1
            case .failed:
                // The app would not take this size (a minimum size, or it moved the window back): put it back.
                notFit+=1
                if let fresh=try? mover.readWindow(token:w.token) { _=placer.place(fresh,to:w.frame) }
            }
        }
        return .done(record:moves.isEmpty ? nil : TidyRecord(screenSet:set,moves:moves,at:Date()),tidied:tidied,notFit:notFit,userMoved:userMoved)
    }

    private func done(_ r: TidyResult) {
        finish()
        switch r {
        case .none: say(lk("这块屏幕上没有可整理的窗口")); model?.logRestore("tidy: nothing to tidy")
        case .tooMany: say(lk("窗口太多，排不下")); model?.logRestore("tidy: too many windows")
        case .noPermission: say(lk("需要辅助功能权限"))
        case .failed(let why): say(lk("没有整理成功")); model?.logRestore("tidy: failed (\(why))")
        case .done(let record,let tidied,let notFit,let userMoved):
            if let record { self.record=record }
            model?.logRestore("tidy: tidied=\(tidied) moved=\(record?.moves.count ?? 0) notFit=\(notFit) userMoved=\(userMoved)")
            var detail=[String]()
            if notFit>0 { detail.append(lk("%@ 个窗口放不下，没有动","\(notFit)")) }
            if userMoved>0 { detail.append(lk("%@ 个窗口刚被你移动，没有动","\(userMoved)")) }
            say(lk("已整理 %@ 个窗口","\(tidied)"),detail:detail.isEmpty ? nil : detail.joined(separator:"，"),undo:record != nil)
        }
    }

    // MARK: Undo

    func undo() {
        guard let record else { say(lk("没有可撤销的整理")); return }
        if let why=blockReason() { say(why); return }
        guard WindowMemory.screenSetKey(RelaunchRestore.displays().map(\.key)) == record.screenSet else {
            self.record=nil; say(lk("屏幕变过，不能撤销")); return
        }
        running=true
        model?.logRestore("tidy: undo start")
        queue.async { [weak self] in
            guard let self else { return }
            var restored=0, skipped=record.moves.count
            if let snapshot=try? self.mover.scan(inspectionBudget:4) {
                let plan=record.undoPlan(windows:snapshot.windows)
                skipped=plan.skipped
                for (w,to) in plan.restore {
                    switch self.placer.place(w,to:to) {
                    case .placed,.alreadyThere: restored+=1
                    default: skipped+=1
                    }
                }
            }
            DispatchQueue.main.async {
                self.finish()
                self.record=nil
                self.model?.logRestore("tidy: undo restored=\(restored) skipped=\(skipped)")
                self.say(lk("已撤销整理 %@ 个窗口","\(restored)"),detail:skipped>0 ? lk("%@ 个窗口已被移动或关闭，没有动","\(skipped)") : nil)
            }
        }
    }
}
