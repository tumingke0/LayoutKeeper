// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class ScenesTests: XCTestCase {
    func scene(_ name: String="写代码",open: [String]=["com.apple.Terminal","com.apple.Notes"],quit: [String]=["com.example.Chat"],layout: SceneLayout=SceneLayout(kind:.named,screen:"monitor-1-2-3",id:"0001")) -> LayoutScene {
        LayoutScene(id:"S1",name:name,openApps:open,quitApps:quit,layout:layout)
    }

    func testRoundTripAndSchema() throws {
        let s=[scene(),LayoutScene(id:"S2",name:"开会",trigger:.ask,triggerScreens:["monitor-1-2-3"])]
        let data=try SceneStore.encode(s)
        XCTAssertEqual(try SceneStore.decode(data),s)
        let json=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        XCTAssertEqual(json["schemaVersion"] as? Int,1)
    }
    func testMissingAndUnknownFieldsStillOpen() throws {
        let json=#"{"schemaVersion":1,"scenes":[{"id":"A","name":"x","future":true,"layout":{"kind":"somethingNew"}}]}"#
        let s=try SceneStore.decode(Data(json.utf8))
        XCTAssertEqual(s.count,1)
        XCTAssertEqual(s[0].openApps,[]); XCTAssertEqual(s[0].trigger,.off); XCTAssertEqual(s[0].layout,.none)
    }
    func testNewerFileIsNotRead() {
        let json=#"{"schemaVersion":2,"scenes":[]}"#
        XCTAssertThrowsError(try SceneStore.decode(Data(json.utf8)))
    }

    func testProblems() {
        XCTAssertEqual(scene().problems,[])
        XCTAssertEqual(scene("  ").problems,["需要一个名称"])
        XCTAssertEqual(scene(open:["a"],quit:["a"]).problems,["同一个应用不能既打开又退出"])
        var s=scene(); s.trigger = .auto
        XCTAssertEqual(s.problems,["选一块接上时运行的屏幕"])
        XCTAssertEqual(scene(layout:SceneLayout(kind:.named,screen:"m")).problems,["选一个布局"])
    }
    func testSummary() {
        XCTAssertEqual(scene().summary,"打开 2 个应用 · 退出 1 个应用 · 布局")
        XCTAssertEqual(LayoutScene(name:"空").summary,"什么也不做")
    }

    func testStepsSkipAppsAlreadyInTheWantedState() {
        let steps=ScenePlanner.steps(scene(open:["a","b","a"],quit:["q","r"]),running:["a","q"])
        XCTAssertEqual(steps,[.quit("q"),.open("b"),.layout(SceneLayout(kind:.named,screen:"monitor-1-2-3",id:"0001"))])
        XCTAssertEqual(ScenePlanner.steps(scene(open:[],quit:[],layout:.none),running:[]),[])
    }

    func testOutcomeTitleAndNotes() {
        var o=SceneOutcome(total:3)
        o.succeeded(); o.succeeded(); o.failed("「微信」没有退出"); o.note("「备忘录」10 秒内没有出窗口")
        XCTAssertEqual(o.title("写代码"),"「写代码」完成 2/3")
        XCTAssertEqual(o.detail,"「微信」没有退出\n「备忘录」10 秒内没有出窗口")
        XCTAssertNil(SceneOutcome(total:0).detail)
    }

    func testLayoutPlanMatchesPerAppAndSkipsWindowsInPlace() {
        let ext=Rect(1512,0,2560,1415), builtIn=Rect(0,38,1512,944)
        let saved=[
            SavedWindow(selector:WindowSelector(bundleID:"term",title:"Untitled"),displayRole:.external,desktopLabel:"1",normalizedFrame:Rect(0,0,0.5,1)),
            SavedWindow(selector:WindowSelector(bundleID:"notes",title:"Untitled"),displayRole:.builtIn,desktopLabel:"1",normalizedFrame:Rect(0,0,1,1)),
            SavedWindow(selector:WindowSelector(bundleID:"gone",title:"x"),displayRole:.external,desktopLabel:"1",normalizedFrame:Rect(0,0,1,1)),
        ]
        let windows=[
            ObservedWindow(token:"1:1",selector:WindowSelector(bundleID:"term",title:"Untitled"),frame:Rect(100,100,600,400),spaceIDs:[3]),
            ObservedWindow(token:"2:1",selector:WindowSelector(bundleID:"notes",title:"Untitled"),frame:Rect(1,39,1512,944),spaceIDs:[1]),
        ]
        let plan=SceneLayoutPlan.plan(saved:saved,windows:windows,external:ext,builtIn:builtIn)
        XCTAssertEqual(plan.moves.map(\.window.token),["1:1"],"same title in two apps never crosses over; the notes window is already there")
        XCTAssertEqual(plan.moves.first?.target,Rect(1512,0,1280,1415))
        XCTAssertEqual(plan.unplaced,1)
        let noExternal=SceneLayoutPlan.plan(saved:saved,windows:windows,external:nil,builtIn:builtIn)
        XCTAssertTrue(noExternal.moves.isEmpty)
        XCTAssertEqual(noExternal.unplaced,2)
    }

    func testConnectGateOncePerMinutePerScreen() {
        var g=SceneConnectGate(); let t=Date(timeIntervalSince1970:0)
        XCTAssertTrue(g.allow("a",at:t))
        XCTAssertFalse(g.allow("a",at:t+30))
        XCTAssertTrue(g.allow("b",at:t+30))
        XCTAssertTrue(g.allow("a",at:t+61))
        let scenes=[LayoutScene(id:"1",name:"off",trigger:.off,triggerScreens:["a"]),LayoutScene(id:"2",name:"on",trigger:.ask,triggerScreens:["a"])]
        XCTAssertEqual(SceneConnectGate.scene(for:"a",in:scenes)?.id,"2")
        XCTAssertNil(SceneConnectGate.scene(for:"b",in:scenes))
    }

    func testUndoIsEmptyOnlyWhenNothingChanged() {
        XCTAssertTrue(SceneUndo(sceneName:"x",quit:[],opened:[],moves:nil).isEmpty)
        XCTAssertFalse(SceneUndo(sceneName:"x",quit:["a"],opened:[],moves:nil).isEmpty)
        XCTAssertTrue(SceneUndo(sceneName:"x",quit:[],opened:[],moves:TidyRecord(screenSet:"b",moves:[],at:Date())).isEmpty)
    }

    func testMenu() {
        let m=SceneMenu(scenes:[.init(id:"S1",name:"写代码",checked:true)],block:nil,canUndo:true).menuItem
        XCTAssertEqual(m.title,"场景")
        XCTAssertEqual(m.children.map(\.id),["scene-run-S1","scene-sep","scene-undo","scene-manage"])
        XCTAssertEqual(m.children.first?.checked,true)
        let empty=SceneMenu(scenes:[],block:"正在处理上一个操作",canUndo:false).menuItem
        XCTAssertEqual(empty.children.map(\.id),["scene-manage"])
        var s=MenuState(); s.scenes=SceneMenu(scenes:[],block:nil,canUndo:false)
        XCTAssertNotNil(StatusMenuModel.build(s).first{ $0.id=="scenes" })
        XCTAssertNil(StatusMenuModel.build(MenuState()).first{ $0.id=="scenes" })
    }

    func testConnectDecision() {
        let ask=LayoutScene(id:"A",name:"开会",trigger:.ask,triggerScreens:["office"])
        let auto=LayoutScene(id:"B",name:"写代码",trigger:.auto,triggerScreens:["home"])
        let off=LayoutScene(id:"C",name:"关",trigger:.off,triggerScreens:["lab"])
        var g=SceneConnectGate(); let t=Date(timeIntervalSince1970:100)
        XCTAssertEqual(g.decide("office",scenes:[ask,auto,off],at:t),.ask(ask))
        XCTAssertEqual(g.decide("home",scenes:[ask,auto,off],at:t),.run(auto))
        XCTAssertEqual(g.decide("lab",scenes:[ask,auto,off],at:t),.none,"trigger off: the usual restore")
        XCTAssertEqual(g.decide("nowhere",scenes:[ask,auto,off],at:t),.none)
        // A flaky cable: plugged again within a minute, nothing runs (and no restore either).
        XCTAssertEqual(g.decide("home",scenes:[ask,auto,off],at:t+20),.recentlyRan(auto))
        XCTAssertEqual(g.decide("home",scenes:[ask,auto,off],at:t+75),.run(auto))
        XCTAssertEqual(g.decide("home",scenes:[],at:t+200),.none,"no scenes: unchanged connect flow")
    }
    func testRunSceneNoticeAction() {
        XCTAssertEqual(NoticeAction.runScene.title,"运行")
        XCTAssertTrue(NoticeRouting.knownActionSets.contains([.runScene]))
    }
}
