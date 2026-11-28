// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class WindowMemoryTests: XCTestCase {
    let builtIn=DisplayBounds(key:"builtin",frame:Rect(0,0,1512,982))
    let monitor=DisplayBounds(key:"monitor-a",frame:Rect(1512,-200,2560,1440))
    func win(_ token: String,_ bundle: String="com.example.editor",title: String="Doc",frame: Rect,ordinary: Bool=true,minimized: Bool=false,fullScreen: Bool=false) -> ObservedWindow {
        ObservedWindow(token:token,selector:WindowSelector(bundleID:bundle,title:title),frame:frame,spaceIDs:[1],ordinary:ordinary,minimized:minimized,fullScreen:fullScreen)
    }

    func testScreenSetKeyIsSortedAndRejectsTwins() {
        XCTAssertEqual(WindowMemory.screenSetKey(["monitor-a","builtin"]),"builtin+monitor-a")
        XCTAssertEqual(WindowMemory.screenSetKey(["builtin","monitor-a"]),"builtin+monitor-a")
        XCTAssertNil(WindowMemory.screenSetKey(["builtin","monitor-a","monitor-a"]))
        XCTAssertNil(WindowMemory.screenSetKey([]))
    }

    func testDisplayIsTheOneShowingMostOfTheWindow() {
        let mostlyMonitor=Rect(1400,100,800,600)
        XCTAssertEqual(WindowMemory.display(for:mostlyMonitor,in:[builtIn,monitor])?.key,"monitor-a")
        XCTAssertEqual(WindowMemory.display(for:Rect(10,10,300,300),in:[builtIn,monitor])?.key,"builtin")
        XCTAssertNil(WindowMemory.display(for:Rect(-5000,0,300,300),in:[builtIn,monitor]))
    }

    func testMemosAreRelativeAndSkipSpecialWindows() {
        let memos=WindowMemory.memos([
            win("1",frame:Rect(1612,0,1000,800)),
            win("2",frame:Rect(100,100,500,400),minimized:true),
            win("3",frame:Rect(100,100,500,400),fullScreen:true),
            win("4",frame:Rect(100,100,500,400),ordinary:false),
            win("5","com.example.mail",title:"Inbox",frame:Rect(20,30,700,500)),
        ],displays:[builtIn,monitor])
        XCTAssertEqual(memos["com.example.editor"],[WindowMemo(selector:WindowSelector(bundleID:"com.example.editor",title:"Doc"),displayKey:"monitor-a",frame:Rect(100,200,1000,800))])
        XCTAssertEqual(memos["com.example.mail"]?.first?.frame,Rect(20,30,700,500))
        XCTAssertEqual(memos.count,2)
    }

    func testAbsoluteFollowsTheDisplayWhereverItIsNow() {
        let m=WindowMemo(selector:WindowSelector(bundleID:"b",title:"t"),displayKey:"monitor-a",frame:Rect(100,200,1000,800))
        XCTAssertEqual(WindowMemory.absolute(m,displays:[builtIn,monitor]),Rect(1612,0,1000,800))
        let movedLeft=DisplayBounds(key:"monitor-a",frame:Rect(-2560,0,2560,1440))
        XCTAssertEqual(WindowMemory.absolute(m,displays:[builtIn,movedLeft]),Rect(-2460,200,1000,800))
        XCTAssertNil(WindowMemory.absolute(m,displays:[builtIn]))
    }

    func testEmptyScanNeverErasesAndChangesAreReported() {
        let now=Date(timeIntervalSince1970:1_000_000)
        let memo=WindowMemo(selector:WindowSelector(bundleID:"a",title:"t"),displayKey:"builtin",frame:Rect(0,0,10,10))
        var f=WindowMemoryFile(screenSet:"builtin")
        XCTAssertEqual(f.merge(["a":[memo]],at:now),["a"])
        XCTAssertEqual(f.merge(["a":[]],at:now.addingTimeInterval(60)),[])
        XCTAssertEqual(f.apps["a"]?.windows,[memo])
        XCTAssertEqual(f.apps["a"]?.lastSeen,now)
        XCTAssertEqual(f.merge(["a":[memo]],at:now.addingTimeInterval(120)),[],"same windows: nothing to write")
        XCTAssertEqual(f.apps["a"]?.lastSeen,now.addingTimeInterval(120))
    }

    func testWindowCapAndExpiry() {
        let now=Date(timeIntervalSince1970:5_000_000)
        let many=(0..<60).map{ WindowMemo(selector:WindowSelector(bundleID:"a",title:"t\($0)"),displayKey:"builtin",frame:Rect(0,0,10,10)) }
        var f=WindowMemoryFile(screenSet:"builtin")
        f.merge(["a":many],at:now.addingTimeInterval(-31*86_400))
        XCTAssertEqual(f.apps["a"]?.windows.count,WindowMemory.maxWindowsPerApp)
        f.merge(["b":[many[0]]],at:now.addingTimeInterval(-29*86_400))
        XCTAssertEqual(f.prune(now:now),1)
        XCTAssertEqual(Set(f.apps.keys),["b"])
    }

    func testFileRoundTrips() throws {
        var f=WindowMemoryFile(screenSet:"builtin+monitor-a")
        f.merge(["a":[WindowMemo(selector:WindowSelector(bundleID:"a",document:"file:///x",title:"x"),displayKey:"builtin",frame:Rect(1,2,3,4))]],at:Date(timeIntervalSince1970:100))
        let enc=JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec=JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(WindowMemoryFile.self,from:enc.encode(f)),f)
    }

    func testLaunchStormAndBoot() {
        var s=LaunchStorm(); let t=Date(timeIntervalSince1970:0)
        XCTAssertFalse(s.note(at:t)); XCTAssertFalse(s.note(at:t+1)); XCTAssertFalse(s.note(at:t+2))
        XCTAssertTrue(s.note(at:t+3))
        XCTAssertFalse(s.note(at:t+30),"old launches fall out of the window")
        XCTAssertTrue(LaunchStorm.justBooted(uptime:60))
        XCTAssertFalse(LaunchStorm.justBooted(uptime:600))
    }
}
