import AppKit
import FrostCore

/// 只跟踪第三方菜单栏图标上的单次 ⌘ 左击。拖动后的回程也不能变成换组。
struct CommandClick {
    private var down: (item: MenuBarItem, point: CGPoint)?

    static func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .control, .option]) == .command
    }

    var isTracking: Bool { down != nil }

    mutating func begin(_ item: MenuBarItem, at point: CGPoint) {
        guard item.canArrange, item.isOnScreen, item.frame.contains(point) else { return }
        down = (item, point)
    }

    /// 允许手指在触控板上按下时轻微抖动。超过 3 pt 留给系统的 ⌘ 拖动。
    mutating func track(_ point: CGPoint) {
        guard let down else { return }
        if hypot(point.x - down.point.x, point.y - down.point.y) > 3 { self.down = nil }
    }

    mutating func finish(at point: CGPoint) -> MenuBarItem? {
        track(point)
        defer { down = nil }
        guard let item = down?.item, item.frame.contains(point) else { return nil }
        return item
    }
}
