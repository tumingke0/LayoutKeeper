// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

/// Fake monitors only: made-up vendor/model numbers, placeholder serials and invented UUIDs.
final class DisplayRefTests: XCTestCase {
    let twinKey="monitor-1111-2222-0"
    func d(_ token: String,_ key: String,port: String?=nil,x: Double,y: Double=0) -> DisplayRefInput { DisplayRefInput(token:token,key:key,portID:port,x:x,y:y) }

    func testStringFormsAndLegacyHash() {
        XCTAssertEqual(DisplayRef(key:"monitor-1-2-3").string,"monitor-1-2-3")
        XCTAssertEqual(DisplayRef(key:"monitor-1-2-3",twin:"pos-2").string,"monitor-1-2-3~pos-2")
        XCTAssertEqual(DisplayRef(string:"monitor-1-2-3~port-usb-c-1"),DisplayRef(key:"monitor-1-2-3",twin:"port-usb-c-1"))
        XCTAssertEqual(DisplayRef(string:"monitor-1-2-3#aaaa-bbbb"),DisplayRef(key:"monitor-1-2-3",twin:"uuid-AAAA-BBBB"))
        XCTAssertTrue(DisplayRef(string:"monitor-1-2-3#aaaa").byUUID)
        XCTAssertEqual(DisplayRef(string:"monitor-1-2-3~"),DisplayRef(key:"monitor-1-2-3"))
    }
    func testCodableAsOneString() throws {
        let r=DisplayRef(key:"monitor-1-2-3",twin:"pos-1")
        let data=try JSONEncoder().encode([r])
        XCTAssertEqual(String(data:data,encoding:.utf8),#"["monitor-1-2-3~pos-1"]"#)
        XCTAssertEqual(try JSONDecoder().decode([DisplayRef].self,from:data),[r])
    }

    func testMonitorsWithoutTwinsKeepTheirPlainKeyWithOrWithoutTheBeta() {
        for allowed in [false,true] {
            let a=DisplayRefs.assign([d("U-BUILTIN","builtin",x:0),d("U-A","monitor-1-2-3",x:1512),d("U-B","monitor-4-5-6",x:-1920)],twinsAllowed:allowed)
            XCTAssertEqual(a.ref("u-a")?.string,"monitor-1-2-3")
            XCTAssertEqual(a.ref("U-B")?.string,"monitor-4-5-6")
            XCTAssertEqual(a.ref("U-BUILTIN")?.string,"builtin")
            XCTAssertTrue(a.ambiguous.isEmpty)
            XCTAssertTrue(a.labels.isEmpty)
        }
    }
    func testTwinsByPortFirst() {
        let a=DisplayRefs.assign([d("U-2",twinKey,port:"usb-c-2",x:0),d("U-1",twinKey,port:"usb-c-1",x:2560)],twinsAllowed:true)
        XCTAssertEqual(a.ref("U-1")?.string,twinKey+"~port-usb-c-1")
        XCTAssertEqual(a.ref("U-2")?.string,twinKey+"~port-usb-c-2")
        XCTAssertEqual(a.labels["U-2"],.left); XCTAssertEqual(a.labels["U-1"],.right)
        XCTAssertTrue(a.ambiguous.isEmpty)
    }
    func testTwinsOnOneDockFallBackToPosition() {
        let a=DisplayRefs.assign([d("U-R",twinKey,port:"usb-c-1",x:2560),d("U-L",twinKey,port:"usb-c-1",x:0)],twinsAllowed:true)
        XCTAssertEqual(a.ref("U-L")?.string,twinKey+"~pos-1")
        XCTAssertEqual(a.ref("U-R")?.string,twinKey+"~pos-2")
        let noPorts=DisplayRefs.assign([d("U-T",twinKey,x:0,y:-1440),d("U-B",twinKey,x:0,y:0)],twinsAllowed:true)
        XCTAssertEqual(noPorts.ref("U-T")?.string,twinKey+"~pos-1")
        XCTAssertEqual(noPorts.labels["U-T"],.above); XCTAssertEqual(noPorts.labels["U-B"],.below)
    }
    func testTwinsThatCantBeToldApartAreAmbiguous() {
        let a=DisplayRefs.assign([d("U-1",twinKey,x:0),d("U-2",twinKey,x:0)],twinsAllowed:true)
        XCTAssertEqual(a.ambiguous,["U-1","U-2"])
        XCTAssertTrue(a.ref("U-1")!.byUUID)
    }
    func testBetaOffKeepsTwinsAmbiguousAsBefore() {
        let a=DisplayRefs.assign([d("U-2",twinKey,port:"usb-c-2",x:0),d("U-1",twinKey,port:"usb-c-1",x:2560)],twinsAllowed:false)
        XCTAssertEqual(a.ambiguous,["U-1","U-2"])
        XCTAssertNil(DisplayRefs.setKey(["U-1","U-2"].map{ DisplayRef(key:a.ref($0)!.key) }))
    }
    func testOrderOfDiscoveryDoesNotMatter() {
        let inputs=[d("U-3",twinKey,x:5120),d("U-1",twinKey,x:0),d("U-2",twinKey,x:2560),d("U-X","monitor-9-9-9",x:-100)]
        let a=DisplayRefs.assign(inputs,twinsAllowed:true), b=DisplayRefs.assign(inputs.reversed(),twinsAllowed:true)
        XCTAssertEqual(a,b)
        XCTAssertEqual(a.ref("U-2")?.string,twinKey+"~pos-2")
        XCTAssertEqual(a.labels["U-3"],.nth(3))
    }
    func testTwinNames() {
        XCTAssertEqual(TwinLabel.left.name("DELL"),"DELL（左边）")
        XCTAssertEqual(TwinLabel.below.name("DELL"),"DELL（下方）")
        XCTAssertEqual(TwinLabel.nth(3).name("DELL"),"DELL（第 3 块）")
    }
    func testSetKey() {
        XCTAssertEqual(DisplayRefs.setKey([DisplayRef(key:"monitor-4-5-6"),DisplayRef(key:"builtin")]),"builtin+monitor-4-5-6")
        XCTAssertNil(DisplayRefs.setKey([DisplayRef(key:"a"),DisplayRef(key:"a")]))
        XCTAssertNil(DisplayRefs.setKey([]))
    }

    // MARK: Migration

    func liveTwins() -> DisplayRefAssignment { DisplayRefs.assign([d("U-L",twinKey,x:0),d("U-R",twinKey,x:2560),d("U-O","monitor-7-7-7",x:5120)],twinsAllowed:true) }
    func testMigrationOfPlainKeys() {
        let live=liveTwins()
        XCTAssertEqual(DisplayRefMigration.migrate("monitor-7-7-7",live:live),.keep)
        XCTAssertEqual(DisplayRefMigration.migrate("monitor-3-3-3",live:live),.keep,"monitor not connected: unchanged")
        XCTAssertEqual(DisplayRefMigration.migrate(twinKey,live:live),.undecided,"an old record is not given to either twin")
        XCTAssertEqual(DisplayRefMigration.migrate(twinKey,live:DisplayRefAssignment()),.keep)
        XCTAssertEqual(DisplayRefMigration.migrate(twinKey+"~pos-1",live:live),.keep)
    }
    func testMigrationOfLegacyUUIDSuffix() {
        let live=liveTwins()
        XCTAssertEqual(DisplayRefMigration.migrate(twinKey+"#u-r",live:live),.rename(twinKey+"~pos-2"))
        XCTAssertEqual(DisplayRefMigration.migrate(twinKey+"#U-GONE",live:live),.rename(twinKey+"~uuid-U-GONE"))
    }
    func testMigrateKeysAndSetKeys() {
        let live=liveTwins()
        let m=DisplayRefMigration.migrateKeys([twinKey+"#U-L":1,"monitor-7-7-7":2,twinKey:3],live:live)
        XCTAssertEqual(m,[twinKey+"~pos-1":1,"monitor-7-7-7":2,twinKey:3])
        XCTAssertEqual(DisplayRefMigration.migrateSetKey("builtin+monitor-7-7-7",live:live),"builtin+monitor-7-7-7")
        XCTAssertNil(DisplayRefMigration.migrateSetKey("builtin+"+twinKey,live:live))
    }
    func testResolutionProfileMigration() {
        let saved=SavedResolution(spec:ResolutionSpec(pointWidth:2560,pointHeight:1440,pixelWidth:2560,pixelHeight:1440,refreshRate:60),name:"Fake",savedAt:Date(timeIntervalSince1970:0))
        let p=ResolutionProfile(entries:["monitor-7-7-7":saved,twinKey+"#U-R":saved],policy:[twinKey+"#U-R":.auto])
        let m=p.migrated(live:liveTwins())
        XCTAssertEqual(Set(m.entries.keys),["monitor-7-7-7",twinKey+"~pos-2"])
        XCTAssertEqual(m.policy[twinKey+"~pos-2"],.auto)
        XCTAssertEqual(ResolutionProfile(entries:["monitor-7-7-7":saved]).migrated(live:liveTwins()),ResolutionProfile(entries:["monitor-7-7-7":saved]),"plain keys: nothing changes")
    }
    func testSceneMigration() {
        let s=LayoutScene(id:"S",name:"x",layout:SceneLayout(kind:.current,screen:twinKey+"#U-L"),trigger:.ask,triggerScreens:["monitor-7-7-7",twinKey])
        let m=s.migrated(live:liveTwins())
        XCTAssertEqual(m.layout.screen,twinKey+"~pos-1")
        XCTAssertEqual(m.triggerScreens,["monitor-7-7-7",twinKey])
        let plain=LayoutScene(id:"P",name:"y",layout:SceneLayout(kind:.current,screen:"monitor-7-7-7"))
        XCTAssertEqual(plain.migrated(live:liveTwins()),plain)
    }
    func testLiveDisplayInput() {
        let l=LiveDisplay(id:5,key:"monitor-1-2-3",uuid:"U-FAKE",name:"Fake",builtIn:false,isMain:false,x:10,y:-20,width:100,height:100,mirrored:false,asleep:false,portID:"usb-c-1")
        XCTAssertEqual(l.refInput,DisplayRefInput(token:"U-FAKE",key:"monitor-1-2-3",portID:"usb-c-1",x:10,y:-20))
    }
}
