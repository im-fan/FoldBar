import FrostCore

/// 使用折栏自己的语言偏好，不改系统语言和第三方应用的名称。
enum AppLanguage: String, CaseIterable {
    case chinese = "zh-Hans", english = "en"

    var name: String { self == .chinese ? "简体中文" : "English" }
    func text(_ chinese: String, _ english: String) -> String { self == .chinese ? chinese : english }

    var appName: String { text("折栏", "FoldBar") }
    var drawer: String { text("抽屉", "Drawer") }
    var menuBar: String { text("菜单栏", "Menu Bar") }
    var moveIcons: String { text("移动图标", "Move Icons") }
    var toMenuBar: String { text("移回菜单栏", "Move to Menu Bar") }
    var toDrawer: String { text("放入抽屉", "Move to Drawer") }
    var done: String { text("完成", "Done") }
    var undo: String { text("撤销", "Undo") }
    var quit: String { text("退出折栏", "Quit FoldBar") }
    var settings: String { text("设置", "Settings") }
    var loading: String { text("正在读取菜单栏…", "Reading menu bar…") }
    var moving: String { text("正在移动…", "Moving…") }
    var revealBar: String { text("请先显示系统菜单栏", "Show the menu bar first") }
    var cannotLocate: String { text("暂时无法定位菜单栏图标", "Can’t locate menu bar icons") }
    var unsupported: String { text("暂不支持当前系统", "Unsupported macOS version") }
    var supportedVersions: String {
        text("折栏仅在 macOS 26 和 27 上管理图标。", "FoldBar manages icons on macOS 26 and 27.")
    }

    /// 保留旧版角标设置的存储值，只翻译显示名称。
    func badgeMode(_ mode: BadgeMode) -> String {
        switch mode {
        case .count: text(mode.rawValue, "Count")
        case .dot: text(mode.rawValue, "Dot")
        case .off: text(mode.rawValue, "Off")
        }
    }

    /// 入口与图标共用 VoiceOver 的角标和操作说明。
    func label(_ name: String, badge: AppBadge?, action: String? = nil) -> String {
        let signal = badge.map { badge in
            badge.text.map { text("角标 \($0)", "Badge \($0)") } ?? text("有提醒", "Notification")
        }
        return [name, signal, action].compactMap { $0 }.joined(separator: text("，", ", "))
    }
}
