import AppKit
import FrostCore
import Observation

@MainActor @Observable
final class BadgeMonitor {
    private(set) var values = [CGWindowID: AppBadge]()
    @ObservationIgnored var onChange: ((AppBadge?) -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var targets = [String: CGWindowID]()
    @ObservationIgnored private var expanded = false
    @ObservationIgnored private var mode = BadgeMode.off

    /// 只在目标、显示模式或轮询周期变化时重启任务，避免随坐标变化重复访问 Dock。
    func update(items: [MenuBarItem], mode: BadgeMode, expanded: Bool) {
        var next = [String: CGWindowID]()
        if mode != .off {
            for item in items {
                guard item.isMovable, let pid = item.pid, let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { continue }
                let path = DockBadgeReader.appPath(url)
                if next[path] == nil { next[path] = item.id }
            }
        }
        guard targets != next || self.expanded != expanded || self.mode != mode else { return }
        task?.cancel()
        if self.mode != mode {
            publish([:])
        } else if targets != next {
            // 只移除目标已变化的角标，避免一次换组让其他应用的角标也闪烁。
            let retained = Set(next.compactMap { path, id in targets[path] == id ? id : nil })
            publish(values.filter { retained.contains($0.key) })
        }
        targets = next
        self.mode = mode
        self.expanded = expanded
        guard !next.isEmpty else { return }
        task = Task { [weak self, next] in
            while !Task.isCancelled {
                let result = await DockBadgeReader.read(targets: next)
                guard !Task.isCancelled, self != nil else { return }
                self?.publish(mode == .dot ? result.mapValues { _ in .dot } : result)
                do { try await Task.sleep(for: .seconds(expanded ? 2 : 15)) } catch { return }
            }
        }
    }

    /// 入口仅提示是否有消息，不对未提供数量的应用求和。
    private func publish(_ snapshot: [CGWindowID: AppBadge]) {
        if values != snapshot { values = snapshot }
        onChange?(snapshot.isEmpty ? nil : .dot)
    }
}
