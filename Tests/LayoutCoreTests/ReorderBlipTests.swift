// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

/// 11/30 13:33: the monitor dropped for under a second (0.8 s between screen events, 2.5 s since the live recorder
/// froze the record) and macOS handed its desktops back with desk 1 recreated and desks 2–5 reversed. The blip was
/// ignored and the next scan recorded the reversed order. Desk IDs and uuids are neutral stand-ins.
final class ReorderBlipTests: XCTestCase {
    let t0=Date(timeIntervalSince1970:4_000_000)
    let mon="shared-external@d:aaaaaa"
    func desks(_ ids: [UInt64]) -> [DeskRef] { ids.map{ DeskRef(id:$0,uuid:"U-\($0)") } }
    func spaces(_ ids: [UInt64],_ display: String="ext") -> [Space] {
        ids.enumerated().map{ Space(id:$0.element,displayToken:display,active:$0.offset==0,uuid:"U-\($0.element)") }
    }
    /// The 13:33 event sequence: gone (recorder) at t0, gone (event) at +1.7, back at +2.5, extra event at +5.4.
    func blip(_ s: inout AttachSession,goneAt: Date?) {
        s.note(wake:false,at:t0+1.7,fingerprint:"one",monitorKeyNow:nil,goneAt:goneAt)
        s.note(wake:false,at:t0+2.5,fingerprint:"two",monitorKeyNow:mon,goneAt:goneAt)
        s.note(wake:false,at:t0+5.4,fingerprint:"two",monitorKeyNow:mon,goneAt:goneAt)
    }

    func testDeskOrderCheck() {
        let rec=desks([10,13,14,15,16])
        XCTAssertEqual(DeskOrderCheck.compare(recorded:rec,now:spaces([10,13,14,15,16])),.same)
        XCTAssertEqual(DeskOrderCheck.compare(recorded:rec,now:spaces([25,16,15,14,13])),.reordered)
        XCTAssertEqual(DeskOrderCheck.compare(recorded:rec,now:spaces([10,16,15,14,13])),.reordered)
        XCTAssertEqual(DeskOrderCheck.compare(recorded:rec,now:spaces([25,13,14,15,16])),.firstRenumbered)
        XCTAssertEqual(DeskOrderCheck.compare(recorded:rec,now:spaces([10,13,14,15,16,17])),.changed)
        XCTAssertEqual(DeskOrderCheck.compare(recorded:[],now:spaces([10])),.unknown)
    }
    func testSameOrderBlipIsStillIgnored() {
        var s=AttachSession(initialMonitorKey:mon)
        blip(&s,goneAt:t0)
        guard case .ignored(let note)=s.evaluate(at:t0+8.5,fingerprint:"two",monitorKey:mon,deskOrder:{ .same }) else { return XCTFail() }
        XCTAssertTrue(note.contains("blip ignored"))
        XCTAssertNil(s.takeStartNote())
    }
    func testShortBlipWithoutRecorderGapAndUnknownOrderIsIgnored() {
        var s=AttachSession(initialMonitorKey:mon)
        blip(&s,goneAt:nil)
        guard case .ignored=s.evaluate(at:t0+8.5,fingerprint:"two",monitorKey:mon,deskOrder:{ .unknown }) else { return XCTFail() }
    }
    func testReversedOrderBlipStartsARestore() {
        var s=AttachSession(initialMonitorKey:mon)
        blip(&s,goneAt:nil)    // even with only the 0.8 s event gap
        var asked=0
        XCTAssertEqual(s.evaluate(at:t0+8.5,fingerprint:"two",monitorKey:mon,deskOrder:{ asked+=1; return .reordered }),.start(id:1,monitorKey:mon,retry:false))
        XCTAssertEqual(asked,1)
        XCTAssertTrue(s.takeStartNote()?.contains("reordered") == true)
        XCTAssertNil(s.takeStartNote(),"logged once")
    }
    func testFirstDeskRenumberedBlipStartsARestore() {
        var s=AttachSession(initialMonitorKey:mon)
        blip(&s,goneAt:nil)
        XCTAssertEqual(s.evaluate(at:t0+8.5,fingerprint:"two",monitorKey:mon,deskOrder:{ .firstRenumbered }),.start(id:1,monitorKey:mon,retry:false))
    }
    func testGapCountsFromTheRecorderFreeze() {
        // 0.8 s between events, 2.5 s since the recorder saw the display go: a replug unless the order is unchanged.
        var s=AttachSession(initialMonitorKey:mon)
        blip(&s,goneAt:t0)
        XCTAssertEqual(s.evaluate(at:t0+8.5,fingerprint:"two",monitorKey:mon,deskOrder:{ .unknown }),.start(id:1,monitorKey:mon,retry:false))
        XCTAssertTrue(s.takeStartNote()?.contains("2.50s") == true)
    }
    func testOldFreezeDoesNotCount() {
        // A freeze from an earlier unplug (long before this debounce window) is not this drop.
        var s=AttachSession(initialMonitorKey:mon)
        blip(&s,goneAt:t0-600)
        guard case .ignored=s.evaluate(at:t0+8.5,fingerprint:"two",monitorKey:mon,deskOrder:{ .unknown }) else { return XCTFail() }
    }
    func testOrderIsNotAskedWithoutADrop() {
        // Resolution / arrangement change on the same monitor: not a blip, the order is not read.
        var s=AttachSession(initialMonitorKey:mon)
        s.note(wake:false,at:t0,fingerprint:"one",monitorKeyNow:mon)
        var asked=false
        guard case .ignored=s.evaluate(at:t0+3.2,fingerprint:"one",monitorKey:mon,deskOrder:{ asked=true; return .reordered }) else { return XCTFail() }
        XCTAssertFalse(asked)
    }

    // MARK: - Live record

    let ext="ext"
    func snap(_ ids: [UInt64]) -> Snapshot {
        let displays=[Display(token:"builtin",name:"内建",role:.builtIn,visible:Rect(0,33,1512,949)),Display(token:ext,name:"Ext",role:.external,visible:Rect(-204,-1050,1920,1050))]
        let w=ObservedWindow(token:"9001:1",selector:WindowSelector(bundleID:"a.b",title:"T"),frame:Rect(-204,-1050,800,600),spaceIDs:[ids[1]])
        return Snapshot(session:UUID(),topology:"t",displays:displays,spaces:spaces([1],"builtin")+spaces(ids,ext),windows:[w])
    }
    func frozen(_ ids: [UInt64]) -> LiveLayoutRecord {
        LiveLayoutRecord(key:"shared-external",monitor:.sharedExternal,displayToken:ext,recordedAt:t0,windows:[],desks:desks(ids)).freezing(ceiling:nil,at:t0)
    }
    func testFrozenRecordIsKeptAgainstAReorderedScan() {
        let rec=frozen([10,13,14,15,16])
        let v=LiveRecordTrust.assess(snapshot:snap([25,16,15,14,13]),displayToken:ext,previous:rec,screenLocked:false,sinceWake:nil,frozenUnused:true,sinceScreenEvent:19)
        guard case .skip(let why)=v else { return XCTFail("\(v)") }
        XCTAssertTrue(why.contains("macOS reordered desktops"))
        // Same order: recorded as usual.
        XCTAssertEqual(LiveRecordTrust.assess(snapshot:snap([10,13,14,15,16]),displayToken:ext,previous:rec,screenLocked:false,sinceWake:nil,frozenUnused:true,sinceScreenEvent:19),.normal)
    }
    func testReorderedScanIsRecordedOnceTheRestoreTookTheRecord() {
        let rec=frozen([10,13,14,15,16])
        XCTAssertEqual(LiveRecordTrust.assess(snapshot:snap([25,16,15,14,13]),displayToken:ext,previous:rec,screenLocked:false,sinceWake:nil,frozenUnused:false,sinceScreenEvent:19),.normal)
    }
    func testUserDragInMissionControlIsRecorded() {
        // No screen event recently (or ever): an order change is the user's own.
        let live=LiveLayoutRecord(key:"shared-external",monitor:.sharedExternal,displayToken:ext,recordedAt:t0,windows:[],desks:desks([10,13,14,15,16]))
        XCTAssertEqual(LiveRecordTrust.assess(snapshot:snap([10,15,13,14,16]),displayToken:ext,previous:live,screenLocked:false,sinceWake:nil,frozenUnused:false,sinceScreenEvent:nil),.normal)
        XCTAssertEqual(LiveRecordTrust.assess(snapshot:snap([10,15,13,14,16]),displayToken:ext,previous:live,screenLocked:false,sinceWake:nil,frozenUnused:false,sinceScreenEvent:600),.normal)
        // Even a frozen record nobody used gives way once the screens have been quiet for the hold.
        let rec=frozen([10,13,14,15,16])
        XCTAssertEqual(LiveRecordTrust.assess(snapshot:snap([10,15,13,14,16]),displayToken:ext,previous:rec,screenLocked:false,sinceWake:nil,frozenUnused:true,sinceScreenEvent:LiveRecordTrust.reorderHold+1),.normal)
        // And the attach session never sees a drag: no display event, nothing pending.
        var s=AttachSession(initialMonitorKey:mon)
        XCTAssertEqual(s.evaluate(at:t0,fingerprint:"two",monitorKey:mon,deskOrder:{ .reordered }),.idle)
    }
}
