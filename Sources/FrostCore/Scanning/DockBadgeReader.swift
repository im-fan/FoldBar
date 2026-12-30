import AppKit
import ApplicationServices

/// 不保留原始文本。100 表示数量超过两位数或来源只给了 99+。
public enum AppBadge: Equatable, Sendable {
    case dot, count(Int)

    /// Dock 角标可能是忙碌标志、叹号等，不能从自由文本中提取数量。
    public init?(label: String?) {
        guard let raw = label?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw == "99+" { self = .count(100); return }
        let digits = raw.compactMap(\.wholeNumberValue)
        guard digits.count == raw.count, digits.allSatisfy({ $0 < 10 }) else { self = .dot; return }
        let number = digits.reduce(0) { min(100, 10 * $0 + $1) }
        guard number > 0 else { return nil }
        self = .count(number)
    }

    public var text: String? {
        guard case let .count(n) = self else { return nil }
        return n > 99 ? "99+" : String(n)
    }
}

public enum DockBadgeReader {
    /// 按最外层应用包匹配，允许菜单栏进程是主应用的嵌套 helper。
    public static func appPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if let suffix = path.range(of: ".app/") { path = String(path[..<suffix.upperBound].dropLast()) }
        return path
    }

    /// targets 为应用路径到首个抽屉图标 ID 的映射。只向匹配项查询状态，不访问通知中心。
    @concurrent public static func read(targets: [String: CGWindowID]) async -> [CGWindowID: AppBadge] {
        guard AXIsProcessTrusted(),
              let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .first?.processIdentifier else { return [:] }
        let dock = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(dock, AXExtrasReader.messagingTimeout)
        let children: [AXUIElement] = AXExtrasReader.copy(dock, kAXChildrenAttribute) ?? []
        guard let list = children.first(where: { AXExtrasReader.copy($0, kAXRoleAttribute) == kAXListRole }),
              let items: [AXUIElement] = AXExtrasReader.copy(list, kAXChildrenAttribute) else { return [:] }
        var result: [CGWindowID: AppBadge] = [:]
        for item in items {
            if Task.isCancelled { break }
            guard AXExtrasReader.copy(item, kAXSubroleAttribute) == kAXApplicationDockItemSubrole,
                  let url: URL = AXExtrasReader.copy(item, kAXURLAttribute),
                  let id = targets[appPath(url)] else { continue }
            result[id] = AppBadge(label: AXExtrasReader.copy(item, "AXStatusLabel"))
        }
        return result
    }
}
