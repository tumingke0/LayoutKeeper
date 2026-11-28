// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class RelaunchPlanTests: XCTestCase {
    let builtIn=DisplayBounds(key:"builtin",frame:Rect(0,0,1512,982))
    let monitor=DisplayBounds(key:"monitor-a",frame:Rect(1512,0,2560,1440))
    func memo(_ title: String,doc: String?=nil,on display: String="monitor-a",_ frame: Rect) -> WindowMemo {
        WindowMemo(selector:WindowSelector(bundleID:"app",document:doc,title:title),displayKey:display,frame:frame)
    }
    func win(_ token: String,_ title: String,doc: String?=nil,_ frame: Rect,minimized: Bool=false) -> ObservedWindow {
        ObservedWindow(token:token,selector:WindowSelector(bundleID:"app",document:doc,title:title),frame:frame,spaceIDs:[1],minimized:minimized)
    }

    func testMatchesByDocumentThenTitleThenLastOne() {
        let memos=[memo("A",doc:"file:///a",Rect(0,0,500,500)),memo("Notes",Rect(10,10,500,500)),memo("Old title",Rect(20,20,500,500))]
        let wins=[win("w1","Renamed",doc:"file:///a",Rect(0,0,1,1)),win("w2","Notes",Rect(0,0,1,1)),win("w3","Untitled",Rect(0,0,1,1))]
        let pairs=RelaunchPlan.match(memos,wins)
        XCTAssertEqual(pairs.map{ "\($0.0.selector.title)=\($0.1.token)" },["A=w1","Notes=w2","Old title=w3"])
    }

    func testAmbiguousWindowsAreNotPaired() {
        let memos=[memo("Untitled",Rect(0,0,500,500)),memo("Untitled",Rect(40,40,500,500))]
        let wins=[win("w1","Untitled",Rect(0,0,1,1)),win("w2","Untitled",Rect(0,0,1,1))]
        XCTAssertTrue(RelaunchPlan.match(memos,wins).isEmpty)
        // Two left on one side, one on the other: no guessing either.
        XCTAssertTrue(RelaunchPlan.match(memos,[win("w1","Other",Rect(0,0,1,1))]).isEmpty)
    }

    func testMinimizedWindowsAreNotCandidates() {
        let pairs=RelaunchPlan.match([memo("A",Rect(0,0,500,500))],[win("w1","A",Rect(0,0,1,1),minimized:true)])
        XCTAssertTrue(pairs.isEmpty)
    }

    func testPlanMovesOnlyWindowsThatAreFarAndUntouched() {
        let memos=[memo("Far",Rect(100,100,800,600)),memo("Near",Rect(1000,100,800,600)),memo("Dragged",Rect(100,800,800,600))]
        let far=win("far","Far",Rect(200,200,700,500))
        let near=win("near","Near",Rect(1512+1010,110,790,610))
        let dragged=win("drag","Dragged",Rect(300,300,800,600))
        let plan=RelaunchPlan.plan(memos:memos,windows:[far,near,dragged],displays:[builtIn,monitor],
                                   firstSeen:["far":far.frame,"near":near.frame,"drag":Rect(0,0,800,600)])
        XCTAssertEqual(plan.moves,[RelaunchPlan.Move(window:far,target:Rect(1612,100,800,600))])
        XCTAssertEqual(Set(plan.skips.map{ "\($0.token):\($0.reason)" }),["near:already there","drag:moved after opening"])
    }

    func testDisconnectedOrShrunkDisplayIsSkipped() {
        let w=win("w","A",Rect(0,0,400,400))
        var plan=RelaunchPlan.plan(memos:[memo("A",Rect(100,100,800,600))],windows:[w],displays:[builtIn],firstSeen:[:])
        XCTAssertEqual(plan.skips,[RelaunchPlan.Skip(token:"w",reason:"display not connected")])
        let small=DisplayBounds(key:"monitor-a",frame:Rect(1512,0,1280,720))
        plan=RelaunchPlan.plan(memos:[memo("A",Rect(1000,500,800,600))],windows:[w],displays:[builtIn,small],firstSeen:[:])
        XCTAssertEqual(plan.skips,[RelaunchPlan.Skip(token:"w",reason:"would be off screen")])
        XCTAssertTrue(plan.moves.isEmpty)
    }

    func testUnpairedWindowsAreLeftAlone() {
        let plan=RelaunchPlan.plan(memos:[memo("A",Rect(0,0,500,500))],windows:[win("1","B",Rect(0,0,9,9)),win("2","C",Rect(0,0,9,9))],displays:[monitor],firstSeen:[:])
        XCTAssertTrue(plan.moves.isEmpty)
        XCTAssertEqual(plan.skips.map(\.reason),["no match","no match"])
    }

    func testPlacementCheck() {
        let t=Rect(100,100,800,600)
        XCTAssertTrue(PlacementCheck.landed(Rect(102,99,800,603),target:t))
        XCTAssertFalse(PlacementCheck.landed(Rect(120,100,800,600),target:t))
        XCTAssertFalse(PlacementCheck.landed(nil,target:t))
        XCTAssertEqual(PlacementCheck.verdict(forWriteFailure:"frame changed"),.userMoved)
        XCTAssertEqual(PlacementCheck.verdict(forWriteFailure:"window handle missing"),.failed("window handle missing"))
    }
}
