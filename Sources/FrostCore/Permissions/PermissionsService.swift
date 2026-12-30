import AppKit
import ApplicationServices
import Observation

@MainActor
@Observable
public final class PermissionsService {
    public private(set) var accessibility = false
    /// 两个授权入口共享一次请求。系统异步确认，等待期间只检查权限。
    public private(set) var awaitingAccessibility = false
    public var canManageItems: Bool { accessibility }

    @ObservationIgnored private var pollTask: Task<Void, Never>?

    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var accessibilityObserver: NSObjectProtocol?

    /// Reads once at startup, then refreshes every time the app is activated (e.g. the user switches back from
    /// System Settings). Operations that need permissions (opening Frost Bar, showing the layout editor, before a
    /// move) should also call `refresh()` first.
    public init() {
        refresh()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // System Settings posts this when the user flips an Accessibility switch: pick a grant up at once, also while
        // Frost isn't active (a click on the Frost icon right after granting must not see stale permissions).
        accessibilityObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            // The system updates its trust answer a moment after the notification.
            MainActor.assumeIsolated {
                self?.refresh()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    self?.refresh()
                }
            }
        }
    }

    /// Writes only when a value changes, so per-second polling doesn't trigger Observation updates.
    public func refresh() {
        let ax = AXIsProcessTrusted()
        if ax && awaitingAccessibility { awaitingAccessibility = false }
        if accessibility != ax { accessibility = ax }
    }

    /// 仅在用户主动请求且系统尚未授权时提示。通知、窗口激活和轮询只调用 refresh。
    public func requestAccessibility() {
        refresh()
        guard !accessibility, !awaitingAccessibility else { return }
        awaitingAccessibility = true
        let key = "AXTrustedCheckOptionPrompt" as CFString  // kAXTrustedCheckOptionPrompt
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Opens System Settings' Accessibility pane — or the Privacy & Security overview on macOS 27.3+, where
    /// third-party utilities are configured under System & App Protection Override instead of Accessibility.
    public func openAccessibilitySettings(usePrivacyOverview: Bool = false) {
        open(usePrivacyOverview ? PrivacySettingsPane.privacySecurity : PrivacySettingsPane.accessibility)
    }

    @ObservationIgnored private var pollers = 0

    /// Reference-counted: onboarding, Frost Bar and the layout editor each start/stop while visible; polling only
    /// stops with the last stop.
    public func startPolling() {
        pollers += 1
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    public func stopPolling() {
        pollers = max(0, pollers - 1)
        guard pollers == 0 else { return }
        pollTask?.cancel()
        pollTask = nil
    }

    private func open(_ pane: PrivacySettingsPane) {
        guard let url = pane.url else { return }
        NSWorkspace.shared.open(url)
    }
}
