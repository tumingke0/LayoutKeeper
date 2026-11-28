// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class TidyScreenTests: XCTestCase {
    let area=Rect(0,38,1512,900)
    func win(_ token: String,_ frame: Rect,spaces: [UInt64]=[7],ordinary: Bool=true,minimized: Bool=false,fullScreen: Bool=false,bundle: String="app") -> ObservedWindow {
        ObservedWindow(token:token,selector:WindowSelector(bundleID:bundle,title:token),frame:frame,spaceIDs:spaces,ordinary:ordinary,minimized:minimized,fullScreen:fullScreen)
    }
    func inside(_ r: Rect,_ a: Rect) -> Bool { r.x>=a.x && r.y>=a.y && r.x+r.width<=a.x+a.width && r.y+r.height<=a.y+a.height }
    func overlaps(_ a: Rect,_ b: Rect) -> Bool { WindowMemory.overlap(a,b)>0 }
    func assertTidy(_ slots: [Rect]?,count: Int,in a: Rect,file: StaticString=#filePath,line: UInt=#line) {
        guard let slots else { return XCTFail("no slots",file:file,line:line) }
        XCTAssertEqual(slots.count,count,file:file,line:line)
        for (i,s) in slots.enumerated() {
            XCTAssertTrue(inside(s,a),"slot \(i) outside the area: \(s)",file:file,line:line)
            for j in (i+1)..<max(i+1,slots.count) { XCTAssertFalse(overlaps(s,slots[j]),"slots \(i) and \(j) overlap",file:file,line:line) }
        }
    }

    func testOneWindowFillsTheArea() {
        XCTAssertEqual(TidyLayout.slots(count:1,in:area),[area])
    }
    func testTwoWindowsSideBySide() {
        let s=TidyLayout.slots(count:2,in:area)!
        assertTidy(s,count:2,in:area)
        XCTAssertEqual(s[0].height,900); XCTAssertEqual(s[1].height,900)
        XCTAssertEqual(s[0].x,0); XCTAssertEqual(s[1].x+s[1].width,1512)
        XCTAssertEqual(s[1].x-(s[0].x+s[0].width),TidyLayout.gap)
    }
    func testThreeWindowsBigLeftTwoStackedRight() {
        let s=TidyLayout.slots(count:3,in:area)!
        assertTidy(s,count:3,in:area)
        XCTAssertEqual(s[0].height,900)
        XCTAssertEqual(s[1].x,s[2].x); XCTAssertEqual(s[1].width,s[2].width)
        XCTAssertEqual(s[1].y,38); XCTAssertEqual(s[2].y+s[2].height,938)
    }
    func testFourWindowsTwoByTwo() {
        let s=TidyLayout.slots(count:4,in:area)!
        assertTidy(s,count:4,in:area)
        XCTAssertEqual(Set(s.map(\.x)).count,2); XCTAssertEqual(Set(s.map(\.y)).count,2)
    }
    func testFiveWindowsUseThreeAndTwoWithTheShortRowWider() {
        let s=TidyLayout.slots(count:5,in:area)!
        assertTidy(s,count:5,in:area)
        XCTAssertEqual(Set(s.map(\.y)).count,2)
        XCTAssertEqual(s.filter{ $0.y==s[0].y }.count,3)
        XCTAssertEqual(s[4].x+s[4].width,1512,"last row still reaches the right edge")
        XCTAssertGreaterThan(s[4].width,s[0].width)
    }
    func testNineWindowsThreeByThree() {
        let s=TidyLayout.slots(count:9,in:area)!
        assertTidy(s,count:9,in:area)
        XCTAssertEqual(Set(s.map(\.x)).count,3); XCTAssertEqual(Set(s.map(\.y)).count,3)
    }
    func testOffsetOriginAndSecondScreenOnTheLeft() {
        let left=Rect(-2560,-120,2560,1400)
        for n in 1...9 { assertTidy(TidyLayout.slots(count:n,in:left),count:n,in:left) }
        XCTAssertEqual(TidyLayout.slots(count:2,in:left)![0].x,-2560)
    }
    func testWindowsLargerThanTheScreenGetTheSameSlots() {
        let big=[win("a",Rect(-300,-200,5000,3000)),win("b",Rect(100,100,4000,3000))]
        let s=TidyLayout.slots(count:big.count,in:area)!
        let pairs=TidyLayout.assign(big,to:s)
        XCTAssertEqual(pairs.count,2)
        XCTAssertTrue(pairs.allSatisfy{ inside($0.slot,area) })
    }
    func testTooManyWindowsAreRefusedAndEmptyIsNil() {
        XCTAssertNil(TidyLayout.slots(count:40,in:area))
        XCTAssertNil(TidyLayout.slots(count:0,in:area))
        XCTAssertNil(TidyLayout.slots(count:2,in:Rect(0,0,300,300)))
        XCTAssertNotNil(TidyLayout.slots(count:12,in:Rect(0,0,3440,1400)))
    }
    func testEveryCountUpToTwelveFitsWithoutOverlapOnABigScreen() {
        let big=Rect(0,0,3840,2100)
        for n in 1...12 { assertTidy(TidyLayout.slots(count:n,in:big),count:n,in:big) }
    }
    func testColumnChoiceFollowsTheScreenShape() {
        XCTAssertEqual(TidyLayout.columns(for:6,in:Rect(0,0,1600,900)),3)
        XCTAssertEqual(TidyLayout.columns(for:9,in:Rect(0,0,1600,900)),3)
        XCTAssertGreaterThanOrEqual(TidyLayout.columns(for:8,in:Rect(0,0,3440,1440)),4)
    }

    func testWindowsStayNearWhereTheyWere() {
        let a=win("left-top",Rect(10,40,400,300)), b=win("left-bottom",Rect(10,600,400,300)), c=win("right-top",Rect(1000,40,400,300)), d=win("right-bottom",Rect(1000,600,400,300))
        let s=TidyLayout.slots(count:4,in:area)!
        let m=Dictionary(uniqueKeysWithValues:TidyLayout.assign([d,c,b,a],to:s).map{ ($0.window.token,$0.slot) })
        XCTAssertLessThan(m["left-top"]!.x,m["right-top"]!.x); XCTAssertEqual(m["left-top"]!.y,m["right-top"]!.y)
        XCTAssertLessThan(m["left-top"]!.y,m["left-bottom"]!.y); XCTAssertEqual(m["left-bottom"]!.x,m["left-top"]!.x)
        XCTAssertGreaterThan(m["right-bottom"]!.x,m["left-bottom"]!.x)
    }
    func testAssignIsStableAndUsesEverySlotOnce() {
        let ws=(0..<10).map{ win("w\($0)",Rect(Double($0)*50,100,300,300)) }
        let s=TidyLayout.slots(count:10,in:Rect(0,0,3840,2100))!
        let one=TidyLayout.assign(ws,to:s), two=TidyLayout.assign(ws.reversed(),to:s)
        XCTAssertEqual(one.map{ $0.slot },two.map{ $0.slot })
        XCTAssertEqual(Set(one.map{ $0.slot }).count,10)
    }


    func testCandidates() {
        let all=[win("ok",Rect(0,0,100,100)),win("min",Rect(0,0,100,100),minimized:true),win("full",Rect(0,0,100,100),fullScreen:true),
                 win("panel",Rect(0,0,100,100),ordinary:false),win("other",Rect(0,0,100,100),spaces:[8]),win("every",Rect(0,0,100,100),spaces:[7,8]),win("none",Rect(0,0,100,100),spaces:[])]
        XCTAssertEqual(TidyLayout.candidates(all,activeSpace:7).map(\.token),["ok"])
    }

    func testUndoPlanRestoresOnlyWindowsStillWhereTheyWerePut() {
        let started=Date(timeIntervalSince1970:1000)
        func w(_ t: String,_ f: Rect,bundle: String="app",started s: Date?=started) -> ObservedWindow {
            ObservedWindow(token:t,selector:WindowSelector(bundleID:bundle,title:t),frame:f,spaceIDs:[7],processStartedAt:s)
        }
        let rec=TidyRecord(screenSet:"builtin",moves:[
            .init(token:"1:1",bundleID:"app",startedAt:started,original:Rect(5,5,500,400),placed:Rect(0,38,700,900)),
            .init(token:"1:2",bundleID:"app",startedAt:started,original:Rect(9,9,500,400),placed:Rect(708,38,700,900)),
            .init(token:"1:3",bundleID:"app",startedAt:started,original:Rect(9,9,500,400),placed:Rect(0,38,700,900)),
            .init(token:"1:4",bundleID:"app",startedAt:started,original:Rect(9,9,500,400),placed:Rect(0,38,700,900)),
        ],at:Date())
        let plan=rec.undoPlan(windows:[
            w("1:1",Rect(1,39,700,900)),                       // still there
            w("1:2",Rect(300,200,700,900)),                    // the user moved it
            w("1:3",Rect(0,38,700,900),started:Date(timeIntervalSince1970:2000)), // the app was restarted
            // 1:4 closed
        ])
        XCTAssertEqual(plan.restore.map{ $0.window.token },["1:1"])
        XCTAssertEqual(plan.restore.first?.to,Rect(5,5,500,400))
        XCTAssertEqual(plan.skipped,3)
    }

    func testHotkeysDefaultsAndMigration() throws {
        XCTAssertEqual(HotkeySettings.defaults.keys[.tidy],Hotkey(keyCode:17,modifiers:Hotkey.hyper))
        XCTAssertEqual(HotkeySettings.defaults.keys[.undoTidy],Hotkey(keyCode:32,modifiers:Hotkey.hyper))
        XCTAssertEqual(HotkeySettings.defaults.shown(.tidy)?.display,"⌃⌥⌘T")
        XCTAssertEqual(HotkeySettings.defaults.shown(.undoTidy)?.display,"⌃⌥⌘U")
        // Settings saved before these actions existed get the new keys once; a key cleared later stays cleared.
        var old=HotkeySettings.defaults; old.keys[.tidy]=nil; old.keys[.undoTidy]=nil; old.keys[.save]=Hotkey(keyCode:0,modifiers:[.command,.option])
        var json=try JSONSerialization.jsonObject(with:JSONEncoder().encode(old)) as! [String:Any]
        json["version"]=nil
        let migrated=try JSONDecoder().decode(HotkeySettings.self,from:JSONSerialization.data(withJSONObject:json))
        XCTAssertEqual(migrated.keys[.tidy],HotkeySettings.defaults.keys[.tidy])
        XCTAssertEqual(migrated.keys[.save],Hotkey(keyCode:0,modifiers:[.command,.option]))
        var cleared=migrated; cleared.keys[.tidy]=nil
        let again=try JSONDecoder().decode(HotkeySettings.self,from:JSONEncoder().encode(cleared))
        XCTAssertNil(again.keys[.tidy])
    }
    func testHotkeysAreAllDifferent() {
        let keys=HotkeySettings.defaults.keys.values
        XCTAssertEqual(Set(keys).count,keys.count)
    }

    func testMenuItemsAndNoticeAction() {
        var s=MenuState()
        var items=StatusMenuModel.build(s)
        XCTAssertEqual(items.first{ $0.id=="tidy" }?.title,"整理当前屏幕")
        XCTAssertEqual(items.first{ $0.id=="tidy" }?.hotkey?.display,"⌃⌥⌘T")
        XCTAssertNil(items.first{ $0.id=="undoTidy" })
        s.canUndoTidy=true; s.tidyBlock="需要辅助功能权限"
        items=StatusMenuModel.build(s)
        XCTAssertEqual(items.first{ $0.id=="undoTidy" }?.title,"撤销整理")
        XCTAssertEqual(items.first{ $0.id=="tidy" }?.enabled,false)
        XCTAssertTrue(NoticeRouting.knownActionSets.contains([.undoTidy]))
        XCTAssertEqual(NoticeAction(identifier:NoticeAction.undoTidy.identifier),.undoTidy)
    }
}
