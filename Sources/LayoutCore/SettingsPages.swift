// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import Foundation

/// The settings window's sidebar pages, in sidebar order.
public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, layout, displays, scenes, diagnostics
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .general: lk("通用")
        case .layout: lk("布局")
        case .displays: lk("显示器")
        case .scenes: lk("场景")
        case .diagnostics: lk("诊断")
        }
    }
    public var symbol: String {
        switch self {
        case .general: "gearshape"
        case .layout: "square.split.2x2"
        case .displays: "sun.max"
        case .scenes: "play.rectangle.on.rectangle"
        case .diagnostics: "stethoscope"
        }
    }
    /// The groups a form page shows, top to bottom (the 显示器 / 场景 / 诊断 pages have their own views).
    public var sections: [SettingsSection] {
        switch self {
        case .general: [.language,.keepAwake,.keyboardClean,.notifications,.hotkeys,.launch,.permissions,.updates,.about]
        case .layout: [.layoutMode,.spaceManagement,.reconnect,.relaunch,.autoTile,.crossSpace]
        case .displays, .scenes, .diagnostics: []
        }
    }
}

/// One group (Section) on the 通用 or 布局 page.
public enum SettingsSection: String, CaseIterable, Sendable {
    /// 语言
    case language
    /// 布局模式
    case layoutMode
    /// 桌面管理 (shown only in the shared layout mode)
    case spaceManagement
    /// 接上屏幕时
    case reconnect
    /// 应用重开
    case relaunch
    /// 自动整理
    case autoTile
    /// 防休眠
    case keepAwake
    /// 清理键盘
    case keyboardClean
    /// 通知
    case notifications
    /// 全局快捷键
    case hotkeys
    /// 启动
    case launch
    /// 跨桌面恢复
    case crossSpace
    /// 权限
    case permissions
    /// 更新
    case updates
    /// 关于
    case about
}
