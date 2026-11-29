// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import XCTest
@testable import LayoutCore

final class SettingsPagesTests: XCTestCase {
    func testSidebarOrder() {
        XCTAssertEqual(SettingsTab.allCases,[.general,.layout,.displays,.scenes,.diagnostics])
        XCTAssertEqual(SettingsTab.allCases.map(\.title),["通用","布局","显示器","场景","诊断"])
        XCTAssertEqual(SettingsTab.layout.symbol,"square.split.2x2")
        XCTAssertEqual(Set(SettingsTab.allCases.map(\.symbol)).count,SettingsTab.allCases.count)
    }
    func testGeneralKeepsAppWideGroups() {
        XCTAssertEqual(SettingsTab.general.sections,[.language,.keepAwake,.keyboardClean,.notifications,.hotkeys,.launch,.permissions,.updates,.about])
    }
    func testLayoutHoldsLayoutAndRestoreGroups() {
        XCTAssertEqual(SettingsTab.layout.sections,[.layoutMode,.spaceManagement,.reconnect,.relaunch,.autoTile,.crossSpace])
    }
    func testEveryGroupShowsExactlyOnce() {
        let all=SettingsTab.allCases.flatMap(\.sections)
        XCTAssertEqual(all.count,Set(all).count)
        XCTAssertEqual(Set(all),Set(SettingsSection.allCases))
        XCTAssertTrue(SettingsTab.displays.sections.isEmpty && SettingsTab.scenes.sections.isEmpty && SettingsTab.diagnostics.sections.isEmpty)
    }
    func testSidebarTitlesHaveEnglish() {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let table=NSDictionary(contentsOf:root.appendingPathComponent("Resources/en.lproj/Localizable.strings")) as? [String:String]
        XCTAssertNotNil(table)
        for tab in SettingsTab.allCases { XCTAssertNotNil(table?[tab.title],"missing English for \(tab.title)") }
        XCTAssertEqual(table?["布局"],"Layout")
    }
}
