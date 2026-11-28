// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class DisplayModesTests: XCTestCase {
    // Sample modes of a 27" 4K monitor; numbers are made up for the test.
    func spec(_ w: Int,_ h: Int,px: Int? = nil,pxH: Int? = nil,hz: Int = 60) -> ResolutionSpec {
        ResolutionSpec(pointWidth:w,pointHeight:h,pixelWidth:px ?? w,pixelHeight:pxH ?? h,refreshRate:hz)
    }
    lazy var modes: [LiveMode]=[
        LiveMode(id:1,spec:spec(3840,2160)),
        LiveMode(id:2,spec:spec(2560,1440,px:5120,pxH:2880)),
        LiveMode(id:3,spec:spec(2560,1440)),
        LiveMode(id:4,spec:spec(1920,1080,px:3840,pxH:2160)),
        LiveMode(id:5,spec:spec(1920,1080,px:3840,pxH:2160,hz:30)),
        LiveMode(id:6,spec:spec(640,480),usable:false),
    ]

    // MARK: spec

    func testHiDPIAndLabels() {
        XCTAssertTrue(spec(2560,1440,px:5120,pxH:2880).hiDPI)
        XCTAssertFalse(spec(2560,1440).hiDPI)
        XCTAssertEqual(spec(2560,1440).logText,"2560x1440 px2560x1440 60Hz")
        XCTAssertEqual(spec(2560,1440,px:5120,pxH:2880).logText,"2560x1440 px5120x2880 60Hz hidpi")
        XCTAssertTrue(spec(2560,1440,px:5120,pxH:2880).label.hasPrefix("2560×1440"))
        XCTAssertTrue(spec(2560,1440).label.hasSuffix("60 Hz"))
        XCTAssertFalse(spec(2560,1440,hz:0).label.contains("Hz"))
    }
    func testSameModeToleratesFractionalRateAndUnknownRate() {
        XCTAssertTrue(spec(1920,1080,hz:60).sameMode(as:spec(1920,1080,hz:59)))
        XCTAssertTrue(spec(1920,1080,hz:0).sameMode(as:spec(1920,1080,hz:144)))
        XCTAssertFalse(spec(1920,1080,hz:60).sameMode(as:spec(1920,1080,hz:30)))
        // HiDPI and LoDPI at the same point size are different modes.
        XCTAssertFalse(spec(2560,1440).sameMode(as:spec(2560,1440,px:5120,pxH:2880)))
    }

    // MARK: match

    func testMatchExact() {
        XCTAssertEqual(try ResolutionMatcher.match(spec(2560,1440,px:5120,pxH:2880),in:modes).get().id,2)
        XCTAssertEqual(try ResolutionMatcher.match(spec(2560,1440),in:modes).get().id,3)
        XCTAssertEqual(try ResolutionMatcher.match(spec(1920,1080,px:3840,pxH:2160,hz:30),in:modes).get().id,5)
    }
    func testMatchNeverPicksTheClosest() {
        XCTAssertEqual(ResolutionMatcher.match(spec(3008,1692,px:6016,pxH:3384),in:modes),.failure(.notFound))
        XCTAssertEqual(ResolutionMatcher.match(spec(3840,2160,hz:144),in:modes),.failure(.notFound))
        XCTAssertEqual(ResolutionMatcher.match(spec(2560,1440),in:[]),.failure(.notFound))
    }
    func testMatchSkipsModesNotForTheDesktop() {
        XCTAssertEqual(ResolutionMatcher.match(spec(640,480),in:modes),.failure(.notFound))
    }
    func testMatchPrefersTheExactRate() {
        let list=[LiveMode(id:7,spec:spec(1920,1080,hz:59)),LiveMode(id:8,spec:spec(1920,1080,hz:60))]
        XCTAssertEqual(try ResolutionMatcher.match(spec(1920,1080,hz:60),in:list).get().id,8)
        XCTAssertEqual(try ResolutionMatcher.match(spec(1920,1080,hz:59),in:list).get().id,7)
    }

    // MARK: blocked, twins

    func testTwinKeys() {
        XCTAssertEqual(ResolutionMatcher.twinKeys(["a","b","a"]),["a"])
        XCTAssertEqual(ResolutionMatcher.twinKeys(["a","b"]),[])
    }
    func testBlockedOrder() {
        XCTAssertEqual(ResolutionMatcher.blocked(mirrored:true,asleep:true,twins:true),.ambiguous)
        XCTAssertEqual(ResolutionMatcher.blocked(mirrored:true,asleep:true,twins:false),.mirrored)
        XCTAssertEqual(ResolutionMatcher.blocked(mirrored:false,asleep:true,twins:false),.asleep)
        XCTAssertNil(ResolutionMatcher.blocked(mirrored:false,asleep:false,twins:false))
    }

    // MARK: storage

    func testProfileRoundTrip() throws {
        let p=ResolutionProfile(entries:["monitor-100-200-300":SavedResolution(spec:spec(2560,1440,px:5120,pxH:2880),name:"Monitor",savedAt:Date(timeIntervalSince1970:0))])
        let back=try JSONDecoder().decode(ResolutionProfile.self,from:JSONEncoder().encode(p))
        XCTAssertEqual(back,p)
        XCTAssertEqual(back.schemaVersion,1)
    }

    // MARK: guard

    func testSelfModeGuard() {
        var g=SelfModeGuard()
        let t=Date(timeIntervalSince1970:1000)
        XCTAssertFalse(g.covers([1,2],at:t))
        g.begin(displays:[1,2],label:"resolution-2")
        XCTAssertTrue(g.covers([1,2],at:t+60))      // while awaiting 保留 / 还原
        XCTAssertFalse(g.covers([1],at:t))          // a display went away: a real event
        g.end(at:t)
        XCTAssertTrue(g.covers([1,2],at:t+SelfModeGuard.grace-1))
        XCTAssertFalse(g.covers([1,2],at:t+SelfModeGuard.grace+1))
        g.end(at:t+100)                              // a second end does not extend it
        XCTAssertFalse(g.covers([1,2],at:t+101))
    }

    // MARK: menu

    func testMenuParse() {
        XCTAssertEqual(ResolutionMenu.parse("res.save.4"),.save(4))
        XCTAssertEqual(ResolutionMenu.parse("res.apply.12"),.apply(12))
        XCTAssertNil(ResolutionMenu.parse("res.apply.x"))
        XCTAssertNil(ResolutionMenu.parse("restore"))
    }
    func testMenuOneMonitor() {
        let m=ResolutionMenu(displays:[.init(id:2,name:"Monitor",current:spec(3840,2160),saved:spec(2560,1440,px:5120,pxH:2880))])
        let item=m.menuItem
        XCTAssertEqual(item.id,"resolution"); XCTAssertEqual(item.kind,.submenu)
        let ids=item.children.map(\.id)
        XCTAssertEqual(ids,["res.now.2","res.save.2","res.apply.2"])   // no name row with one monitor
        XCTAssertTrue(item.children[1].enabled)
        XCTAssertTrue(item.children[2].enabled)
        XCTAssertNotNil(item.children[2].reason)                      // shows what was saved
    }
    func testMenuApplyDisabledWithoutSavedOrWhenAlreadyThere() {
        let none=ResolutionMenu(displays:[.init(id:2,name:"M",current:spec(3840,2160),saved:nil)]).menuItem
        XCTAssertFalse(none.children.first{ $0.id=="res.apply.2" }!.enabled)
        XCTAssertTrue(none.children.first{ $0.id=="res.save.2" }!.enabled)
        let same=ResolutionMenu(displays:[.init(id:2,name:"M",current:spec(3840,2160),saved:spec(3840,2160))]).menuItem
        XCTAssertFalse(same.children.first{ $0.id=="res.apply.2" }!.enabled)
    }
    func testMenuBusyAndBlocked() {
        let busy=ResolutionMenu(displays:[.init(id:2,name:"M",current:spec(3840,2160),saved:spec(2560,1440))],busy:"x").menuItem
        XCTAssertFalse(busy.children.contains{ $0.kind == .action && $0.enabled })
        let twins=ResolutionMenu(displays:[.init(id:2,name:"M",current:spec(1920,1080),saved:nil,blocked:.ambiguous),
                                          .init(id:3,name:"M",current:spec(1920,1080),saved:nil,blocked:.ambiguous)]).menuItem
        XCTAssertFalse(twins.children.contains{ $0.kind == .action && $0.enabled })
        XCTAssertTrue(twins.children.contains{ $0.id=="res.name.2" })    // names shown with two monitors
        XCTAssertTrue(twins.children.contains{ $0.id=="res.name.3" })
    }
    func testMenuConflictHintOnlyWhenSomethingRuns() {
        let plain=ResolutionMenu(displays:[.init(id:2,name:"M",current:nil,saved:nil)]).menuItem
        XCTAssertFalse(plain.children.contains{ $0.id=="res.conflict" })
        XCTAssertFalse(plain.children.first{ $0.id=="res.save.2" }!.enabled)   // current mode unreadable
        let bd=ResolutionMenu(displays:[.init(id:2,name:"M",current:spec(1920,1080),saved:nil)],conflicts:["BetterDisplay"]).menuItem
        XCTAssertEqual(bd.children.first?.id,"res.conflict")
        XCTAssertTrue(bd.children.first!.title.contains("BetterDisplay"))
        // Only a hint: saving stays possible.
        XCTAssertTrue(bd.children.first{ $0.id=="res.save.2" }!.enabled)
        XCTAssertNil(ResolutionMenu.conflictHint([]))
    }
    func testStatusMenuShowsResolutionOnlyWhenGiven() {
        var s=MenuState()
        XCTAssertFalse(StatusMenuModel.build(s).contains{ $0.id=="resolution" })
        s.resolution=ResolutionMenu(displays:[.init(id:2,name:"M",current:spec(1920,1080),saved:nil)])
        XCTAssertTrue(StatusMenuModel.build(s).contains{ $0.id=="resolution" })
    }

    // MARK: probe

    func testProbeLinesAndSignature() {
        let e=ResolutionProbe.Entry(id:2,key:"monitor-100-200-300",builtIn:false,current:modes[1],modes:modes)
        let lines=ResolutionProbe.lines([e],reason:"launch")
        XCTAssertEqual(lines.count,2+modes.count)
        XCTAssertTrue(lines[1].contains("current=[2] 2560x1440 px5120x2880 60Hz hidpi"))
        XCTAssertTrue(lines[1].contains("modes=6 usable=5"))
        XCTAssertTrue(lines.contains{ $0.contains("[6]") && $0.contains("not-for-desktop") })
        XCTAssertTrue(lines.contains{ $0.contains("[2]") && $0.hasSuffix(" current") })
        var other=e; other.current=modes[0]
        XCTAssertNotEqual(ResolutionProbe.signature([e]),ResolutionProbe.signature([other]))
        XCTAssertEqual(ResolutionProbe.signature([e]),ResolutionProbe.signature([e]))
    }
}
