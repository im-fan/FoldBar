import Foundation
import FrostCore
import Observation

enum BadgeMode: String, CaseIterable { case count = "数量", dot = "圆点", off = "关闭" }

@MainActor @Observable
final class Preferences {
    private let defaults: UserDefaults
    var language: AppLanguage {
        didSet { defaults.set(language.rawValue, forKey: "language") }
    }
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "enabled") }
    }
    var singleRow: Bool {
        didSet { defaults.set(singleRow, forKey: "singleRow") }
    }
    var badgeMode: BadgeMode {
        didSet { defaults.set(badgeMode.rawValue, forKey: "badge") }
    }
    let autoRehideDelay = 15

    /// 首次安装和没有语言记录的旧版本均默认使用简体中文。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        language = AppLanguage(rawValue: defaults.string(forKey: "language") ?? "") ?? .chinese
        enabled = defaults.bool(forKey: "enabled")
        singleRow = defaults.bool(forKey: "singleRow")
        badgeMode = BadgeMode(rawValue: defaults.string(forKey: "badge") ?? "") ?? .count
    }
}

extension Dictionary where Key == MenuBarSection, Value == [MenuBarItem] {
    /// 菜单栏中的系统项单独显示，不占用应用拖动排序的落点。
    var menuBarApps: [MenuBarItem] { self[.visible, default: []].filter(\.isMovable) }

    /// 内核两个隐藏区保持物理顺序，对外合并成同一个抽屉。
    var drawerItems: [MenuBarItem] { self[.alwaysHidden, default: []] + self[.hidden, default: []] }
}
