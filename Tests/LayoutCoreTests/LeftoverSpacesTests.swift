// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

/// 0.6.18: desktops a monitor leaves on the built-in display. Ids follow the 11-24 log (office unplug at 19:00, home attach at 20:59).
final class LeftoverSpacesTests: XCTestCase {
    let B="BUILTIN", HOME="HOME-DISPLAY", OFFICE="OFFICE-DISPLAY", boot=1_000_000.0
    func sp(_ id: UInt64,_ d: String,active: Bool=false,uuid: String?=nil,kind: SpaceKind = .ordinary) -> Space {
        Space(id:id,displayToken:d,kind:kind,active:active,uuid:uuid ?? "U\(id)")
    }
    /// Built-in [25,26,39,167] plus the office desktops 188,165,164,163; home display attached with 5 desktops.
    func homeAttached(activeBuiltIn: UInt64=25,extra: [Space]=[]) -> [Space] {
        [25,26,39,167,188,165,164,163].map{ sp($0,B,active:$0==activeBuiltIn) } + [279,282,283,284,285].map{ sp($0,HOME,active:$0==283) } + extra
    }
    func officeBatch() -> LeftoverBatch {
        LeftoverBatch(id:"b1",displayToken:OFFICE,unpluggedAt:Date(timeIntervalSince1970:0),spaces:[188,165,164,163].map{ LeftoverSpaceRef(id:$0,uuid:"U\($0)") },bootTime:boot)
    }

    func testMakeBatchFromUnplug() {
        let before=SpaceCensus(external:[260,188,165,164,163],builtIn:[25,26,39,167],externalCount:1)
        let after=[25,26,39,167,188,165,164,163].map{ sp($0,B) }
        let b=LeftoverSpaces.makeBatch(before:before,after:after,builtInToken:B,displayToken:OFFICE,at:Date(),bootTime:boot)
        XCTAssertEqual(b?.spaces.map(\.id),[188,165,164,163])   // 260 (the first desktop) was not moved
        XCTAssertEqual(b?.spaces.map(\.uuid),["U188","U165","U164","U163"])
        XCTAssertEqual(b?.displayToken,OFFICE)
        XCTAssertNil(LeftoverSpaces.makeBatch(before:before,after:[25,26,39,167].map{ sp($0,B) },builtInToken:B,displayToken:OFFICE,at:Date(),bootTime:boot))
    }
    func testRecordReplacesSameMonitorAndCaps() {
        var s=LeftoverStore()
        s=LeftoverSpaces.record(officeBatch(),in:s)
        var again=officeBatch(); again.id="b2"; again.spaces=[LeftoverSpaceRef(id:300,uuid:"U300")]
        s=LeftoverSpaces.record(again,in:s)
        XCTAssertEqual(s.batches.map(\.id),["b2"])
        for i in 0..<5 { s=LeftoverSpaces.record(LeftoverBatch(id:"x\(i)",displayToken:"D\(i)",unpluggedAt:Date(),spaces:[LeftoverSpaceRef(id:UInt64(400+i),uuid:nil)],bootTime:boot),in:s) }
        XCTAssertEqual(s.batches.map(\.id),["x2","x3","x4"])
    }

    func testPlanOffersWholeEmptyBatchOnAnotherMonitor() {
        let r=LeftoverSpaces.plan(officeBatch(),spaces:homeAttached(),builtInToken:B,externalToken:HOME,occupied:[25,279,283],minimizedUnknown:0,bootTime:boot)
        XCTAssertEqual(r,.success(LeftoverPlan(batchID:"b1",ids:[188,165,164,163],activeBuiltIn:25)))
    }
    func testPlanSkips() {
        let spaces=homeAttached()
        func plan(_ b: LeftoverBatch?=nil,spaces s: [Space]?=nil,ext: String?="HOME-DISPLAY",occ: Set<UInt64>?=[],min: Int?=0,bootTime: Double?=nil) -> Result<LeftoverPlan,LeftoverSkip> {
            LeftoverSpaces.plan(b ?? officeBatch(),spaces:s ?? spaces,builtInToken:B,externalToken:ext,occupied:occ,minimizedUnknown:min,bootTime:bootTime ?? boot)
        }
        XCTAssertEqual(plan(ext:OFFICE),.failure(.sameDisplay))
        XCTAssertEqual(plan(ext:"office-display"),.failure(.sameDisplay))   // display UUIDs compare case-insensitively
        var dismissed=officeBatch(); dismissed.dismissed=true
        XCTAssertEqual(plan(dismissed),.failure(.dismissed))
        XCTAssertEqual(LeftoverSpaces.plan(dismissed,spaces:spaces,builtInToken:B,externalToken:HOME,occupied:[],minimizedUnknown:0,bootTime:boot,ignoreDismissed:true).map(\.ids),.success([188,165,164,163]))
        XCTAssertEqual(plan(spaces:spaces+[sp(900,HOME,kind:.fullScreenOrSplit)]),.failure(.fullScreen))
        // One desktop with a window: the whole batch stays (deleting part of it would renumber the rest).
        XCTAssertEqual(plan(occ:[164]),.failure(.hasWindows([7])))
        XCTAssertEqual(plan(occ:nil),.failure(.occupancyUnknown))
        XCTAssertEqual(plan(min:2),.failure(.minimizedUnknown(2)))
        XCTAssertEqual(plan(min:nil),.failure(.minimizedUnknown(nil)))
        XCTAssertEqual(plan(spaces:homeAttached(activeBuiltIn:165)),.failure(.active(6)))
        // The user deleted one: no longer the recorded batch.
        XCTAssertEqual(plan(spaces:spaces.filter{ $0.id != 164 }),.failure(.changed))
        // A desktop the user added after them: they are not the last ones any more.
        XCTAssertEqual(plan(spaces:spaces+[sp(999,B)]),.failure(.notAtEnd))
        // The built-in display must keep at least one desktop.
        let only=[188,165,164,163].map{ sp($0,B) }+[sp(279,HOME,active:true)]
        XCTAssertEqual(plan(spaces:only),.failure(.wouldLeaveNone))
        var big=officeBatch(); big.spaces=(500..<507).map{ LeftoverSpaceRef(id:$0,uuid:"U\($0)") }
        XCTAssertEqual(plan(big,spaces:[sp(25,B,active:true)]+(500..<507).map{ sp($0,B) }),.failure(.tooMany(7)))
        // Back on an external display (macOS gave them back): not planned.
        XCTAssertEqual(plan(spaces:[25,26].map{ sp($0,B,active:$0==25) }+[188,165,164,163].map{ sp($0,HOME) }),.failure(.changed))
    }
    func testPlanUsesUUIDAfterRestart() {
        // After a restart the ids are new; the uuids still match.
        let restarted=[4,5,6,7].map{ sp($0,B,active:$0==4) } + zip([8,9,10,11],[188,165,164,163]).map{ sp(UInt64($0.0),B,uuid:"U\($0.1)") } + [sp(12,HOME,active:true)]
        XCTAssertEqual(LeftoverSpaces.plan(officeBatch(),spaces:restarted,builtInToken:B,externalToken:HOME,occupied:[],minimizedUnknown:0,bootTime:boot+5000).map(\.ids),.success([8,9,10,11]))
        // Without uuids, ids from another boot are never trusted.
        var noUUID=officeBatch(); noUUID.spaces=noUUID.spaces.map{ LeftoverSpaceRef(id:$0.id,uuid:nil) }
        XCTAssertEqual(LeftoverSpaces.plan(noUUID,spaces:homeAttached(),builtInToken:B,externalToken:HOME,occupied:[],minimizedUnknown:0,bootTime:boot+5000),.failure(.changed))
        XCTAssertEqual(LeftoverSpaces.plan(noUUID,spaces:homeAttached().map{ var s=$0; s.uuid=nil; return s },builtInToken:B,externalToken:HOME,occupied:[],minimizedUnknown:0,bootTime:boot).map(\.ids),.success([188,165,164,163]))
    }

    func testPruneReclaimedByTheSameMonitor() {
        // 11-24 09:27: the office display came back and took 188,165,164,163 back.
        let spaces=[25,26,39,167].map{ sp($0,B) }+[248,188,165,164,163].map{ sp($0,OFFICE) }
        let r=LeftoverSpaces.prune(LeftoverStore(batches:[officeBatch()]),spaces:spaces,builtInToken:B,bootTime:boot)
        XCTAssertTrue(r.store.batches.isEmpty)
        XCTAssertTrue(r.notes[0].contains("reclaimed"))
    }
    func testPruneDesktopsDeletedByTheUser() {
        let some=LeftoverSpaces.prune(LeftoverStore(batches:[officeBatch()]),spaces:homeAttached().filter{ ![164,163].contains($0.id) },builtInToken:B,bootTime:boot)
        XCTAssertEqual(some.store.batches.first?.spaces.map(\.id),[188,165])
        XCTAssertTrue(some.notes[0].contains("2 gone"))
        // 11-24 21:17: the user deleted all four by hand.
        let all=LeftoverSpaces.prune(LeftoverStore(batches:[officeBatch()]),spaces:homeAttached().filter{ ![188,165,164,163].contains($0.id) },builtInToken:B,bootTime:boot)
        XCTAssertTrue(all.store.batches.isEmpty)
        let unchanged=LeftoverSpaces.prune(LeftoverStore(batches:[officeBatch()]),spaces:homeAttached(),builtInToken:B,bootTime:boot)
        XCTAssertEqual(unchanged.store,LeftoverStore(batches:[officeBatch()]))
        XCTAssertTrue(unchanged.notes.isEmpty)
    }
    func testPruneAfterRestart() {
        let restarted=[4,5,6,7].map{ sp($0,B) } + zip([8,9,10,11],[188,165,164,163]).map{ sp(UInt64($0.0),B,uuid:"U\($0.1)") }
        let r=LeftoverSpaces.prune(LeftoverStore(batches:[officeBatch()]),spaces:restarted,builtInToken:B,bootTime:boot+5000)
        XCTAssertEqual(r.store.batches.first?.spaces.map(\.id),[8,9,10,11])   // ids refreshed from uuids
        XCTAssertEqual(r.store.batches.first?.bootTime,boot+5000)
        var noUUID=officeBatch(); noUUID.spaces[0].uuid=nil
        XCTAssertTrue(LeftoverSpaces.prune(LeftoverStore(batches:[noUUID]),spaces:restarted,builtInToken:B,bootTime:boot+5000).store.batches.isEmpty)
    }
    func testStoreRoundTripAndBadFile() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("leftover-\(UUID().uuidString)",isDirectory:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url=dir.appendingPathComponent("live/"+LeftoverSpaces.fileName)
        var b=officeBatch(); b.dismissed=true
        try LeftoverSpaces.save(LeftoverStore(batches:[b]),to:url)
        XCTAssertEqual(LeftoverSpaces.load(from:url),LeftoverStore(batches:[b]))
        let text=try String(contentsOf:url,encoding:.utf8)
        XCTAssertFalse(text.contains("serial"))
        try "not json".write(to:url,atomically:true,encoding:.utf8)
        XCTAssertEqual(LeftoverSpaces.load(from:url),LeftoverStore())
        XCTAssertEqual(LeftoverSpaces.load(from:dir.appendingPathComponent("missing.json")),LeftoverStore())
    }
    func testSkipTextsAndTransience() {
        XCTAssertTrue(LeftoverSkip.hasWindows([5]).transient); XCTAssertTrue(LeftoverSkip.active(5).transient); XCTAssertTrue(LeftoverSkip.fullScreen.transient)
        XCTAssertFalse(LeftoverSkip.sameDisplay.transient); XCTAssertFalse(LeftoverSkip.notAtEnd.transient); XCTAssertFalse(LeftoverSkip.dismissed.transient)
        XCTAssertEqual(LeftoverSkip.hasWindows([5]).userText,"桌面里有窗口，不删")
        XCTAssertEqual(LeftoverSkip.active(5).userText,"要删的桌面正在使用")
        XCTAssertTrue(LeftoverSkip.hasWindows([5,6]).description.contains("5,6"))
    }
    /// The unplug-time removal stays hidden and forced off; this feature never goes through it.
    func testHiddenAutoRemoveStaysOff() {
        XCTAssertFalse(AutoSpaces.removeAvailable)
        XCTAssertFalse(AutoSpaces.removeEffective(stored:true))
    }
    func testBootTimeReadable() { XCTAssertGreaterThan(LeftoverSpaces.bootTime(),1_500_000_000) }

    // MARK: 0.6.18 who blocks a batch
    func testBlockersNameTheAppsOnTheBusyDesktops() {
        let spaces=homeAttached()
        let r=LeftoverSpaces.plan(officeBatch(),spaces:spaces,builtInToken:B,externalToken:HOME,occupied:[25,164,279],minimizedUnknown:0,bootTime:boot)
        XCTAssertEqual(r,.failure(.hasWindows([7])))
        let occ=[LeftoverSpaces.Occupant(space:164,token:"1631:900",app:"Antigravity"),LeftoverSpaces.Occupant(space:164,token:"1631:901",app:"Antigravity"),
                 LeftoverSpaces.Occupant(space:25,token:"77:1",app:"Finder"),LeftoverSpaces.Occupant(space:279,token:"2:2",app:"Chrome")]
        let b=LeftoverSpaces.blockers(positions:[7],spaces:spaces,builtInToken:B,occupants:occ)
        XCTAssertEqual(b,[LeftoverSpaces.Blocker(position:7,apps:["Antigravity"],tokens:["1631:900","1631:901"])])
        XCTAssertEqual(LeftoverSpaces.blockedText(b),"第 7 个桌面还有 Antigravity，移走后可删除")
        XCTAssertEqual(LeftoverSpaces.blockersLog(b),"7: Antigravity 1631:900,1631:901")
        XCTAssertEqual(LeftoverSpaces.blockers(positions:[99],spaces:spaces,builtInToken:B,occupants:occ),[])
        let two=[LeftoverSpaces.Blocker(position:5,apps:["A"],tokens:[]),LeftoverSpaces.Blocker(position:6,apps:["B","A"],tokens:[])]
        XCTAssertEqual(LeftoverSpaces.blockedText(two),"第 5、6 个桌面还有 A、B，移走后可删除")
        XCTAssertEqual(LeftoverSpaces.blockedText([LeftoverSpaces.Blocker(position:5,apps:[],tokens:[])]),"第 5 个桌面还有 窗口，移走后可删除")
    }

    // MARK: 0.6.19 「多出的空桌面」 先问我 / 自动删除

    func testCleanupSettingDefaultsToAsk() {
        XCTAssertEqual(LeftoverCleanup.defaultValue,.ask)
        XCTAssertEqual(LeftoverCleanup.stored(nil),.ask)
        XCTAssertEqual(LeftoverCleanup.stored("bogus"),.ask)
        XCTAssertEqual(LeftoverCleanup.stored("auto"),.auto)
        XCTAssertEqual(LeftoverCleanup.allCases.map(\.title),["先问我","自动删除"])
        XCTAssertEqual(LeftoverCleanup.preferenceKey,"leftoverCleanup")
        // The hidden unplug-time removal stays forced off, whatever this setting says.
        XCTAssertFalse(AutoSpaces.removeAvailable)
        XCTAssertFalse(AutoSpaces.removeEffective(stored:true))
    }
    func step(_ spaces: [Space],mode: LeftoverCleanup,auto: Bool=true,switchOK: Bool=true,occ: Set<UInt64>?=[]) -> LeftoverStep {
        let stack=LeftoverSpaces.planStack([officeBatch()],spaces:spaces,builtInToken:B,externalToken:HOME,occupied:occ,minimizedUnknown:0,bootTime:boot)
        return LeftoverSpaces.step(stack,mode:mode,autoAllowed:auto,switchAllowed:switchOK)
    }
    func testAskOffersAutoRemoves() {
        let plan=LeftoverPlan(batchID:"b1",ids:[188,165,164,163],activeBuiltIn:25)
        XCTAssertEqual(step(homeAttached(),mode:.ask),.offer(plan))
        XCTAssertEqual(step(homeAttached(),mode:.auto),.remove(plan))
        // Not after an attach that restored (e.g. at launch): auto mode only offers.
        XCTAssertEqual(step(homeAttached(),mode:.auto,auto:false),.offer(plan))
    }
    func testCurrentDesktopInBatchSwitchesAwayThenDeletesOrOffers() {
        // The user stayed on 165 (one of the leftovers) after the restore: switch to 167, the last own built-in desktop.
        let onLeftover=homeAttached(activeBuiltIn:165)
        XCTAssertEqual(step(onLeftover,mode:.ask),.switchAway(to:167))
        XCTAssertEqual(step(onLeftover,mode:.auto),.switchAway(to:167))
        XCTAssertEqual(LeftoverSpaces.planStack([officeBatch()],spaces:onLeftover,builtInToken:B,externalToken:HOME,occupied:[],minimizedUnknown:0,bootTime:boot).switchTarget,167)
        // After the switch the same check deletes (auto) or offers right away (ask).
        let after=homeAttached(activeBuiltIn:167)
        XCTAssertEqual(step(after,mode:.auto),.remove(LeftoverPlan(batchID:"b1",ids:[188,165,164,163],activeBuiltIn:167)))
        XCTAssertEqual(step(after,mode:.ask),.offer(LeftoverPlan(batchID:"b1",ids:[188,165,164,163],activeBuiltIn:167)))
        // Already switched once this arrival (or too long after the attach): no second switch, the usual skip.
        XCTAssertEqual(step(onLeftover,mode:.auto,switchOK:false),.skip(.active(6)))
    }
    func testNonEmptyBatchIsNeverDeletedOrSwitched() {
        // A window on one leftover desktop: nothing is deleted, even in auto mode, and the user is not switched.
        XCTAssertEqual(step(homeAttached(),mode:.auto,occ:[164]),.skip(.hasWindows([7])))
        XCTAssertEqual(step(homeAttached(activeBuiltIn:165),mode:.auto,occ:[164]),.skip(.hasWindows([7])))
        XCTAssertEqual(step(homeAttached(activeBuiltIn:165),mode:.ask,occ:[163]),.skip(.hasWindows([8])))
        // Window locations unreadable: no delete, no switch.
        XCTAssertEqual(step(homeAttached(activeBuiltIn:165),mode:.auto,occ:nil),.skip(.occupancyUnknown))
        // Not at the end any more (the user added a desktop after them): no delete.
        XCTAssertEqual(step(homeAttached(extra:[sp(999,B)]),mode:.auto),.skip(.notAtEnd))
    }
    func testRemovedNoticeText() {
        XCTAssertEqual(LeftoverSpaces.removedTitle(4),"已删除 4 个空桌面")
        XCTAssertEqual(LeftoverSpaces.removedJoinedTitle(restore:"已恢复 5 个窗口",count:4),"已恢复 5 个窗口 · 已删除 4 个空桌面")
    }
    func testCleanupStringsHaveEnglish() {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let table=NSDictionary(contentsOf:root.appendingPathComponent("Resources/en.lproj/Localizable.strings")) as? [String:String]
        XCTAssertNotNil(table)
        for key in ["多出的空桌面","先问我","自动删除","另一块屏留在内置屏上的空桌面。接上屏幕并恢复后处理，有窗口的不删。","已删除 %@ 个空桌面"," · 已删除 %@ 个空桌面"] {
            XCTAssertNotNil(table?[key],"missing English for \(key)")
            XCTAssertFalse(key.contains("——"))
        }
        XCTAssertEqual(table?["已删除 %@ 个空桌面"],"Removed %@ empty desktops")
    }

    // MARK: 0.6.19 stacked batches, own prompt, quieter log

    /// Built-in [25,26,39,167] + an older batch A (188,165) + a newer batch B (300,301) stacked behind it.
    let OLD="OLD-DISPLAY"
    func batchA(dismissed: Bool=false) -> LeftoverBatch {
        LeftoverBatch(id:"A",displayToken:OLD,unpluggedAt:Date(timeIntervalSince1970:0),spaces:[188,165].map{ LeftoverSpaceRef(id:$0,uuid:"U\($0)") },bootTime:boot,dismissed:dismissed)
    }
    func batchB(dismissed: Bool=false) -> LeftoverBatch {
        LeftoverBatch(id:"B",displayToken:OFFICE,unpluggedAt:Date(timeIntervalSince1970:100),spaces:[300,301].map{ LeftoverSpaceRef(id:$0,uuid:"U\($0)") },bootTime:boot,dismissed:dismissed)
    }
    func stacked(active: UInt64=25,between: [UInt64]=[]) -> [Space] {
        ([25,26,39,167,188,165]+between+[300,301]).map{ sp($0,B,active:$0==active) } + [279,282].map{ sp($0,HOME,active:$0==279) }
    }
    func stack(_ batches: [LeftoverBatch],_ spaces: [Space],occ: Set<UInt64>?=[],min: Int?=0,allow: Set<String>=[]) -> LeftoverStack {
        LeftoverSpaces.planStack(batches,spaces:spaces,builtInToken:B,externalToken:HOME,occupied:occ,minimizedUnknown:min,bootTime:boot,allowDismissed:allow)
    }

    func testOlderBatchBehindNewerIsNotStuckAnyMore() {
        // Alone, the older batch is not at the end (0.6.18 kept it forever)...
        XCTAssertEqual(LeftoverSpaces.plan(batchA(),spaces:stacked(),builtInToken:B,externalToken:HOME,occupied:[],minimizedUnknown:0,bootTime:boot),.failure(.notAtEnd))
        // ...stacked with the newer one, both go in one delete.
        let s=stack([batchA(),batchB()],stacked())
        XCTAssertEqual(s.result,.success(LeftoverPlan(batchID:"B",ids:[188,165,300,301],activeBuiltIn:25,batchIDs:["B","A"])))
        XCTAssertEqual(s.batchIDs,["B","A"])
        XCTAssertTrue(s.leftOut.isEmpty)
        if case .success(let p)=s.result { XCTAssertEqual(p.key,"A,B") }
    }
    func testStackNeedsBatchesNextToEachOther() {
        // A desktop of the user's own between them: only the end batch is planned, the older one stays.
        let s=stack([batchA(),batchB()],stacked(between:[400]))
        XCTAssertEqual(s.result.map(\.ids),.success([300,301]))
        XCTAssertEqual(s.result.map(\.batchIDs),.success(["B"]))
        XCTAssertEqual(s.leftOut["A"],.notAtEnd)
    }
    func testStackWindowsKeepWholeBatches() {
        // A window in the older batch: the newer (end) batch is still deleted whole, the older one stays whole.
        let a=stack([batchA(),batchB()],stacked(),occ:[165])
        XCTAssertEqual(a.result.map(\.ids),.success([300,301]))
        XCTAssertEqual(a.leftOut["A"],.hasWindows([6]))
        // A window in the end batch: nothing is deleted (the older one is behind it).
        let b=stack([batchA(),batchB()],stacked(),occ:[300])
        XCTAssertEqual(b.result,.failure(.hasWindows([7])))
        XCTAssertEqual(b.batchIDs,["B","A"])
        // Window locations unreadable: nothing.
        XCTAssertEqual(stack([batchA(),batchB()],stacked(),occ:nil).result,.failure(.occupancyUnknown))
    }
    func testStackRespectsDismissed() {
        // The user closed the notice for the end batch: it stays, and the older one behind it can't go either.
        let s=stack([batchA(),batchB(dismissed:true)],stacked())
        XCTAssertEqual(s.result,.failure(.dismissed))
        XCTAssertEqual(s.leftOut["B"],.dismissed); XCTAssertEqual(s.leftOut["A"],.notAtEnd)
        // The older one closed: only the end batch goes.
        let t=stack([batchA(dismissed:true),batchB()],stacked())
        XCTAssertEqual(t.result.map(\.batchIDs),.success(["B"]))
        XCTAssertEqual(t.leftOut["A"],.dismissed)
        // An explicit 删除 click on the offered batches may include a closed one.
        XCTAssertEqual(stack([batchA(dismissed:true),batchB()],stacked(),allow:["A"]).result.map(\.batchIDs),.success(["B","A"]))
    }
    func testStackKeepsOneDesktopAndPerRunLimit() {
        // Everything on the built-in display is leftover: the front batch stays so one desktop is left.
        let only=[188,165,300,301].map{ sp($0,B,active:$0==188) }+[sp(279,HOME,active:true)]
        let s=stack([batchA(),batchB()],only)
        XCTAssertEqual(s.result.map(\.batchIDs),.success(["B"]))
        XCTAssertEqual(s.leftOut["A"],.wouldLeaveNone)
        // Per-run limit (6): whole batches from the end only.
        var big=batchA(); big.spaces=(500..<505).map{ LeftoverSpaceRef(id:$0,uuid:"U\($0)") }
        let spaces=([25]+Array(500..<505)+[300,301]).map{ sp($0,B,active:$0==25) }+[sp(279,HOME,active:true)]
        let t=stack([big,batchB()],spaces)
        XCTAssertEqual(t.result.map(\.ids),.success([300,301]))
        XCTAssertEqual(t.leftOut["A"],.tooMany(7))
    }
    func testStackSwitchesOffAnyLeftoverDesktop() {
        // The user is on a desktop of the older batch: switch to 167 (belongs to no batch), then delete / offer both.
        let s=stack([batchA(),batchB()],stacked(active:165))
        XCTAssertEqual(s.result,.failure(.active(6)))
        XCTAssertEqual(s.switchTarget,167)
        XCTAssertEqual(LeftoverSpaces.step(s,mode:.auto,autoAllowed:true,switchAllowed:true),.switchAway(to:167))
        XCTAssertEqual(LeftoverSpaces.step(s,mode:.ask,autoAllowed:true,switchAllowed:true),.switchAway(to:167))
        let after=stack([batchA(),batchB()],stacked(active:167))
        XCTAssertEqual(LeftoverSpaces.step(after,mode:.ask,autoAllowed:true,switchAllowed:true),.offer(LeftoverPlan(batchID:"B",ids:[188,165,300,301],activeBuiltIn:167,batchIDs:["B","A"])))
        XCTAssertEqual(LeftoverSpaces.step(after,mode:.auto,autoAllowed:true,switchAllowed:true),.remove(LeftoverPlan(batchID:"B",ids:[188,165,300,301],activeBuiltIn:167,batchIDs:["B","A"])))
        // A switch target is never a desktop of a batch (even one left out for windows).
        let busy=stack([batchA(),batchB()],stacked(active:300),occ:[165])
        XCTAssertEqual(busy.result,.failure(.active(7)))
        XCTAssertEqual(busy.switchTarget,167)
    }
    func testOwnPromptTitle() {
        XCTAssertEqual(LeftoverSpaces.promptTitle(3),"内置屏还有 3 个空桌面")
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let table=NSDictionary(contentsOf:root.appendingPathComponent("Resources/en.lproj/Localizable.strings")) as? [String:String]
        XCTAssertEqual(table?["内置屏还有 %@ 个空桌面"],"%@ empty desktops on the built-in display")
        XCTAssertNotNil(table?["删除内置屏上多出的 %@ 个空桌面？"])
        XCTAssertNil(table?[" · 内置屏还有 %@ 个空桌面"])   // never added to the restore notice any more
    }
    func testRetryBacksOff() {
        XCTAssertEqual((0..<6).map{ LeftoverSpaces.retryDelay(attempt:$0) },[60,300,900,900,900,900])
        XCTAssertEqual(LeftoverSpaces.retryDelay(attempt:-1),60)
    }
}
