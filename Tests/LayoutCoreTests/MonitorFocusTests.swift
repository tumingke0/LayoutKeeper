// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class MonitorFocusTests: XCTestCase {
    typealias C = MonitorFocus.Candidate
    let a=C(key:"monitor-1111-2222-1",token:"T-A",x:1800,twin:false)
    let b=C(key:"monitor-3333-4444-2",token:"T-B",x:-1920,twin:false)
    let c=C(key:"monitor-5555-6666-3",token:"T-C",x:3800,twin:false)

    /// The rule before 04: the one external monitor, else none.
    func oldRule(_ list: [C]) -> Int? { list.count==1 ? 0 : nil }

    func testBetaOffIsTheOldRuleWhateverIsFocused() {
        for list in [[],[a],[a,b],[a,b,c],[C(key:"k",token:"t",x:0,twin:true)]] {
            for focus in [nil,a.key,b.key,"monitor-gone"] {
                XCTAssertEqual(MonitorFocus.pick(list,enabled:false,focusedKey:focus),oldRule(list),"\(list.count) \(String(describing:focus))")
            }
        }
    }
    func testOneMonitorIsPickedEvenWithBetaOn() {
        XCTAssertEqual(MonitorFocus.pick([a],enabled:true,focusedKey:nil),0)
        XCTAssertEqual(MonitorFocus.pick([a],enabled:true,focusedKey:"monitor-gone"),0)
        XCTAssertNil(MonitorFocus.pick([],enabled:true,focusedKey:nil))
    }
    func testBetaOnUsesTheFocusedMonitor() {
        XCTAssertEqual(MonitorFocus.pick([a,b,c],enabled:true,focusedKey:c.key),2)
        XCTAssertEqual(MonitorFocus.pick([a,b,c],enabled:true,focusedKey:a.key),0)
    }
    func testBetaOnDefaultsToTheLeftmost() {
        XCTAssertEqual(MonitorFocus.pick([a,b,c],enabled:true,focusedKey:nil),1)
        XCTAssertEqual(MonitorFocus.pick([a,b,c],enabled:true,focusedKey:"monitor-gone"),1)
        let tieA=C(key:"monitor-7-8-1",token:"T-2",x:0,twin:false), tieB=C(key:"monitor-7-8-2",token:"T-1",x:0,twin:false)
        XCTAssertEqual(MonitorFocus.pick([tieA,tieB],enabled:true,focusedKey:nil),1)
    }
    func testTwinsAreNeverPicked() {
        let t1=C(key:"monitor-9-9-0",token:"T-1",x:-3000,twin:true), t2=C(key:"monitor-9-9-0",token:"T-2",x:-1000,twin:true)
        XCTAssertEqual(MonitorFocus.pick([t1,t2,a],enabled:true,focusedKey:nil),2)
        XCTAssertEqual(MonitorFocus.pick([t1,t2,a],enabled:true,focusedKey:t1.key),2)
        XCTAssertNil(MonitorFocus.pick([t1,t2],enabled:true,focusedKey:nil))
    }
    func testStillConnectedBetaOffIsTheOldCheck() {
        let lists: [[(key: String,token: String)]]=[[],[(a.key,a.token)],[(a.key,"T-OTHER")],[(b.key,b.token)],[(a.key,a.token),(b.key,b.token)]]
        for list in lists {
            let old=list.count==1 && list[0].key==a.key && list[0].token==a.token
            XCTAssertEqual(MonitorFocus.stillConnected(list,key:a.key,token:a.token,enabled:false),old)
        }
    }
    func testStillConnectedBetaOnFindsTheMonitorAmongSeveral() {
        let list: [(key: String,token: String)]=[(a.key,a.token),(b.key,b.token)]
        XCTAssertTrue(MonitorFocus.stillConnected(list,key:b.key,token:b.token,enabled:true))
        XCTAssertFalse(MonitorFocus.stillConnected(list,key:b.key,token:"T-OTHER",enabled:true))
        XCTAssertFalse(MonitorFocus.stillConnected(list,key:c.key,token:c.token,enabled:true))
    }
    func testBlockerMessages() {
        XCTAssertNil(MonitorFocus.blocker(count:2,picked:true,enabled:true))
        XCTAssertEqual(MonitorFocus.blocker(count:0,picked:false,enabled:false),"未连接外接屏")
        XCTAssertEqual(MonitorFocus.blocker(count:2,picked:false,enabled:false),"目前只支持一块外接屏")
        XCTAssertEqual(MonitorFocus.blocker(count:2,picked:false,enabled:true),"同型号的屏这一版还不能分别保存布局")
    }
    func testMenuWithoutFocusIsUnchanged() {
        var s=MenuState(); s.monitorName="Desk"; s.savedAt=Date(); s.windowCount=3
        let items=StatusMenuModel.build(s)
        XCTAssertFalse(items.contains{ $0.id=="monitorFocus" })
        XCTAssertEqual(items[0].id,"hdr.layout"); XCTAssertEqual(items[1].title,StatusMenuModel.statusLine(s))
        var none=MenuState(); none.monitorName=nil
        let noItems=StatusMenuModel.build(none)
        XCTAssertEqual(noItems.first{ $0.id=="save" }?.reason,"未连接外接屏")
    }
    func testMenuWithSeveralMonitors() {
        var s=MenuState(); s.monitorName="Left"
        s.monitorFocus=MonitorFocusMenu(entries:[.init(name:"Left",active:true),.init(name:"Right",active:false),.init(name:"Twin",active:false,blocked:"x")])
        let items=StatusMenuModel.build(s)
        XCTAssertTrue(items[1].title.hasPrefix("已连接 3 块外接屏 · Left"))
        let menu=items[2]
        XCTAssertEqual(menu.id,"monitorFocus")
        XCTAssertEqual(menu.children.map(\.id),["monitorFocus-0","monitorFocus-1","monitorFocus-2"])
        XCTAssertEqual(menu.children.map(\.checked),[true,false,false])
        XCTAssertEqual(menu.children.map(\.enabled),[true,true,false])
        XCTAssertFalse(menu.children.contains{ $0.id.contains(".") })
        var twins=s; twins.monitorName=nil
        let t=StatusMenuModel.build(twins)
        XCTAssertEqual(t[1].title,"已连接 3 块外接屏")
        XCTAssertEqual(t.first{ $0.id=="save" }?.reason,"同型号的屏这一版还不能分别保存布局")
    }
}
