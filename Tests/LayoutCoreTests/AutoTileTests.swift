// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class AutoTileTests: XCTestCase {
    let area=Rect(0,25,1600,975)
    func w(_ t: String,_ f: Rect,bundle: String = "com.example.app",space: UInt64 = 7,ordinary: Bool = true,minimized: Bool = false,fullScreen: Bool = false) -> ObservedWindow {
        ObservedWindow(token:t,selector:WindowSelector(bundleID:bundle,title:t),frame:f,spaceIDs:[space],ordinary:ordinary,minimized:minimized,fullScreen:fullScreen)
    }
    func layout(_ o: AutoTilePlanner.Outcome) -> [AutoTilePlanner.Placement] { if case .layout(let p)=o { return p }; return [] }

    // MARK: Off = nothing changes

    func testDefaultSettingsAreOffEverywhere() throws {
        let s=AutoTileSettings()
        XCTAssertFalse(s.anyOn)
        XCTAssertTrue(AutoTileGate.screens(s,connected:[("builtin",false),("monitor-1-2-3",false)],held:false).isEmpty)
        var c=AutoTileGate.Conditions(); c.settingsOn=s.anyOn
        XCTAssertEqual(AutoTileGate.pauseReason(c),"off")
        let decoded=try JSONDecoder().decode(AutoTileSettings.self,from:Data("{}".utf8))
        XCTAssertEqual(decoded,AutoTileSettings())
    }
    func testMenuOtherwiseUnchangedWithTheSubmenu() {
        var s=MenuState(); s.monitorName="Desk"; s.savedAt=Date(); s.windowCount=2
        let before=StatusMenuModel.build(s)
        s.autoTile=AutoTileMenu(screens:[.init(name:"Built-in",on:false)],paused:false)
        let after=StatusMenuModel.build(s)
        XCTAssertEqual(after.filter{ $0.id != "autoTile" },before)
        let item=after.first{ $0.id=="autoTile" }!
        XCTAssertEqual(item.children.map(\.id),["autoTile-screen-0","autoTile-sep","autoTile-settings"])
        XCTAssertFalse(item.children.contains{ $0.id.contains(".") })
    }
    func testMenuWithAScreenOn() {
        let m=AutoTileMenu(screens:[.init(name:"A",on:true),.init(name:"B",on:false,blocked:"x")],paused:false)
        XCTAssertEqual(m.item.children.map(\.id),["autoTile-screen-0","autoTile-screen-1","autoTile-sep","autoTile-pause","autoTile-settings"])
        XCTAssertEqual(m.item.children.map(\.checked),[true,false,false,false,false])
        XCTAssertFalse(m.item.children[1].enabled)
        XCTAssertEqual(m.item.children[3].title,"暂停自动整理")
        XCTAssertEqual(m.item.children[3].hotkey?.display,"⌃⌥⌘P")
        let paused=AutoTileMenu(screens:[.init(name:"A",on:true)],paused:true)
        XCTAssertEqual(paused.item.title,"自动整理（已暂停）")
        XCTAssertEqual(paused.item.children.first{ $0.id==AutoTileMenu.pauseID }?.title,"继续自动整理")
    }

    // MARK: Hotkeys

    func testNewDefaultKeysAvoidOursAndShojis() {
        let d=HotkeySettings.defaults
        XCTAssertEqual(d.shown(.autoTileSwap)?.display,"⌃⌥⌘N")
        XCTAssertEqual(d.shown(.autoTilePromote)?.display,"⌃⌥⌘M")
        XCTAssertEqual(d.shown(.autoTilePause)?.display,"⌃⌥⌘P")
        XCTAssertEqual(Set(d.keys.values).count,d.keys.count)
        XCTAssertFalse(d.keys.values.contains(Hotkey(keyCode:17,modifiers:[.control,.option])))
        XCTAssertTrue(HotkeyRegistrar.register(d){ _,_ in true }.values.allSatisfy{ $0 == .active })
    }
    func testWithAutoTileOffTheSystemGetsExactlyTheOldKeys() {
        var attempted=[HotkeyAction]()
        let status=HotkeyRegistrar.register(HotkeySettings.defaults.registering(autoTileOn:false)) { a,_ in attempted.append(a); return true }
        XCTAssertEqual(attempted,[.save,.restore,.undo,.tidy,.undoTidy])
        XCTAssertEqual(status[.autoTileSwap],.unset)
        XCTAssertEqual(HotkeySettings.defaults.registering(autoTileOn:true),.defaults)
        var custom=HotkeySettings.defaults; custom.keys[.save]=Hotkey(keyCode:0,modifiers:[.command,.shift])
        XCTAssertEqual(custom.registering(autoTileOn:false).keys[.save],custom.keys[.save])
    }
    func testOlderSettingsKeepTheirKeysAndGetTheNewOnes() throws {
        let v1="""
        {"enabled":true,"version":1,"keys":["save",{"keyCode":1,"modifiers":11},"restore",{"keyCode":15,"modifiers":11},"undo",{"keyCode":6,"modifiers":11},"tidy",{"keyCode":17,"modifiers":11},"undoTidy",{"keyCode":32,"modifiers":11}]}
        """
        let s=try JSONDecoder().decode(HotkeySettings.self,from:Data(v1.utf8))
        XCTAssertEqual(s,HotkeySettings.defaults)
        for a in [HotkeyAction.save,.restore,.undo,.tidy,.undoTidy] { XCTAssertEqual(s.keys[a],HotkeySettings.defaults.keys[a]) }
    }
    func testANewDefaultKeyAlreadyInUseIsLeftUnset() throws {
        let v1="""
        {"enabled":true,"version":1,"keys":["save",{"keyCode":45,"modifiers":11}]}
        """
        let s=try JSONDecoder().decode(HotkeySettings.self,from:Data(v1.utf8))
        XCTAssertEqual(s.keys[.save],Hotkey(keyCode:45,modifiers:Hotkey.hyper))
        XCTAssertNil(s.keys[.autoTileSwap])
        XCTAssertNotNil(s.keys[.autoTilePause])
    }

    // MARK: Settings

    func testSettingsPerScreenAndExcludedApps() throws {
        var s=AutoTileSettings()
        s.set("monitor-1-2-3",on:true); s.set("builtin",on:true); s.set("builtin",on:true)
        XCTAssertEqual(s.screens,["builtin","monitor-1-2-3"])
        s.set("builtin",on:false)
        XCTAssertEqual(s.screens,["monitor-1-2-3"])
        s.exclude("com.example.b"); s.exclude("com.example.a"); s.exclude("com.example.a"); s.exclude("")
        XCTAssertEqual(s.excludedApps,["com.example.a","com.example.b"])
        s.include("com.example.a")
        XCTAssertEqual(try JSONDecoder().decode(AutoTileSettings.self,from:JSONEncoder().encode(s)),s)
        XCTAssertEqual(AutoTileGate.screens(s,connected:[("builtin",false),("monitor-1-2-3",false)],held:false),["monitor-1-2-3"])
        XCTAssertEqual(AutoTileGate.screens(s,connected:[("monitor-1-2-3",true)],held:false),[])
        XCTAssertEqual(AutoTileGate.screens(s,connected:[("monitor-1-2-3",false)],held:true),[])
    }
    func testSkipsDialogsFullScreenMinimizedExcludedAndUnfit() {
        var s=AutoTileSettings(); s.exclude("com.example.skip")
        let ws=[w("a",Rect(0,25,800,600)),w("panel",Rect(0,25,300,200),ordinary:false),w("full",Rect(0,0,1600,1000),fullScreen:true),
                w("min",Rect(0,25,800,600),minimized:true),w("other",Rect(0,25,800,600),space:9),w("ex",Rect(0,25,800,600),bundle:"com.example.skip"),w("stuck",Rect(0,25,800,600))]
        XCTAssertEqual(AutoTilePlanner.candidates(ws,activeSpace:7,settings:s,skipped:["stuck"]).map(\.token),["a"])
    }

    // MARK: Order and plan

    func testFirstOrderMovesWindowsLeast() {
        let ws=[w("right",Rect(900,100,600,600)),w("left",Rect(50,100,600,600))]
        XCTAssertEqual(AutoTilePlanner.updatedOrder([],windows:ws,area:area),["left","right"])
    }
    func testOrderIsStableNewWindowsGoLastGoneOnesDrop() {
        let ws=[w("a",Rect(900,100,600,600)),w("b",Rect(50,100,600,600)),w("n2",Rect(500,0,10,10)),w("n1",Rect(100,0,10,10))]
        XCTAssertEqual(AutoTilePlanner.updatedOrder(["a","gone","b"],windows:ws,area:area),["a","b","n1","n2"])
        // The same windows wherever they are now: same order (no jumping around).
        let moved=ws.map{ var x=$0; x.frame=Rect(Double.random(in:0...1000),100,500,500); return x }
        XCTAssertEqual(AutoTilePlanner.updatedOrder(["a","b","n1","n2"],windows:moved,area:area),["a","b","n1","n2"])
    }
    func testPlanUsesTheTidyGridInOrder() {
        let ws=[w("a",Rect(0,25,10,10)),w("b",Rect(0,25,10,10)),w("c",Rect(0,25,10,10))]
        let p=layout(AutoTilePlanner.plan(order:["b","a","c"],windows:ws,area:area))
        XCTAssertEqual(p.map(\.token),["b","a","c"])
        XCTAssertEqual(p.map(\.frame),TidyLayout.slots(count:3,in:area))
        XCTAssertGreaterThan(p[0].frame.height,p[1].frame.height)
    }
    func testPlanIsTheSameEveryTime() {
        let ws=(0..<5).map{ w("w\($0)",Rect(Double($0)*50,25,400,300)) }
        let order=AutoTilePlanner.updatedOrder([],windows:ws,area:area)
        let first=AutoTilePlanner.plan(order:order,windows:ws,area:area)
        let placed=layout(first).map{ p in w(p.token,p.frame) }
        let again=AutoTilePlanner.updatedOrder(order,windows:placed,area:area)
        XCTAssertEqual(again,order)
        XCTAssertEqual(AutoTilePlanner.plan(order:again,windows:placed,area:area),first)
        XCTAssertTrue(AutoTilePlanner.moves(layout(first),windows:placed).isEmpty)
    }
    func testOnlyWindowsNotInTheirCellMove() {
        let ws=[w("a",Rect(0,25,796,975)),w("b",Rect(300,300,400,400))]
        let p=layout(AutoTilePlanner.plan(order:["a","b"],windows:ws,area:area))
        XCTAssertEqual(AutoTilePlanner.moves(p,windows:ws).map(\.token),["b"])
    }
    func testTooManyMovesNothing() {
        let small=Rect(0,0,700,500)
        let ws=(0..<9).map{ w("w\($0)",Rect(0,0,100,100)) }
        XCTAssertEqual(AutoTilePlanner.plan(order:ws.map(\.token),windows:ws,area:small),.tooMany(count:9))
        XCTAssertEqual(AutoTilePlanner.plan(order:[],windows:[],area:small),.nothing)
    }

    // MARK: Hotkeys and drops

    func testSwapWithNextAndPromote() {
        XCTAssertEqual(AutoTilePlanner.swapWithNext(["a","b","c"],token:"a"),["b","a","c"])
        XCTAssertEqual(AutoTilePlanner.swapWithNext(["a","b","c"],token:"c"),["c","b","a"])
        XCTAssertNil(AutoTilePlanner.swapWithNext(["a"],token:"a"))
        XCTAssertNil(AutoTilePlanner.swapWithNext(["a","b"],token:"x"))
        XCTAssertEqual(AutoTilePlanner.promote(["a","b","c"],token:"c"),["c","a","b"])
        XCTAssertNil(AutoTilePlanner.promote(["a","b"],token:"a"))
    }
    func testDropOnAnotherCellSwapsElsewhereGoesBack() {
        let ws=[w("a",Rect(0,0,1,1)),w("b",Rect(0,0,1,1)),w("c",Rect(0,0,1,1))]
        let p=layout(AutoTilePlanner.plan(order:["a","b","c"],windows:ws,area:area))
        // a dragged so its centre is over c's cell (bottom right).
        let overC=Rect(p[2].frame.x+50,p[2].frame.y+20,600,300)
        XCTAssertEqual(AutoTilePlanner.drop(["a","b","c"],token:"a",frame:overC,placements:p),["c","b","a"])
        // Moved a little inside its own cell, or off the grid: no change (it goes back to its cell).
        XCTAssertNil(AutoTilePlanner.drop(["a","b","c"],token:"a",frame:Rect(40,60,700,800),placements:p))
        XCTAssertNil(AutoTilePlanner.drop(["a","b","c"],token:"a",frame:Rect(5000,60,700,800),placements:p))
    }

    // MARK: Pauses and screens going away

    func testEveryPauseReason() {
        var c=AutoTileGate.Conditions(); c.settingsOn=true
        XCTAssertNil(AutoTileGate.pauseReason(c))
        var p=c; p.userPaused=true; XCTAssertEqual(AutoTileGate.pauseReason(p),"paused")
        p=c; p.trusted=false; XCTAssertEqual(AutoTileGate.pauseReason(p),"no permission")
        p=c; p.locked=true; XCTAssertEqual(AutoTileGate.pauseReason(p),"screen locked")
        p=c; p.asleep=true; XCTAssertEqual(AutoTileGate.pauseReason(p),"asleep")
        for other in ["attach session","resolution switch","scene","reopen restore","tidy screen","display change"] {
            p=c; p.otherFeature=other; XCTAssertEqual(AutoTileGate.pauseReason(p),other)
        }
    }
    func testHoldAfterAScreenGoesAway() {
        var h=AutoTileHold()
        h.update(screenCount:2,attachRunning:false); XCTAssertFalse(h.held)
        h.update(screenCount:1,attachRunning:false); XCTAssertTrue(h.held)
        h.update(screenCount:0,attachRunning:false); XCTAssertTrue(h.held)
        h.update(screenCount:1,attachRunning:false); XCTAssertTrue(h.held)
        h.update(screenCount:2,attachRunning:true); XCTAssertTrue(h.held, "waits for restoring on connect")
        h.update(screenCount:2,attachRunning:false); XCTAssertFalse(h.held)
        h.update(screenCount:3,attachRunning:true); XCTAssertFalse(h.held, "a new screen does not hold")
        h.update(screenCount:2,attachRunning:false); XCTAssertTrue(h.held)
        h.release(); XCTAssertFalse(h.held)
        h.update(screenCount:2,attachRunning:false); XCTAssertFalse(h.held)
    }
}
