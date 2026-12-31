import AppKit
import FrostCore
import Observation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var model: AppModel?
    private var frostBar: FrostBarController?

    private var settings: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel(backend: RunningOS.backend)
        self.model = model
        model.openSettings = { [weak self] in self?.showEditor() }
        model.yieldLayoutEditor = { [weak self] in self?.settings?.window.close() }
        if model.isMenuBarSupported {
            let drawer = FrostBarController(app: model)
            frostBar = drawer
            model.closeDrawer = { [weak drawer] in drawer?.close(animated: false, reason: "reveal") }
            model.toggleFrostBar = { [weak drawer] in drawer?.toggle() }
            model.newItems.isPaused = { [weak drawer, weak model] in
                drawer?.isOpen == true || drawer?.pendingActivation != nil || model?.editor.isQuickMoving == true
            }
        }
        model.start()
        // 每次启动检查一次，菜单栏初始化和辅助功能授权均独立于网络请求。
        Task { await model.updates.check() }
        observeLanguage()
        if !model.preferences.enabled || !model.permissions.canManageItems || !model.isMenuBarSupported {
            showEditor()
        }
    }

    /// SwiftUI 直接观察语言，常驻的 AppKit 窗口和状态项需同步刷新。
    private func observeLanguage() {
        guard let model else { return }
        let language = withObservationTracking {
            model.preferences.language
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLanguage() }
        }
        settings?.window.title = language.appName
        model.sections.refreshLabels()
    }

    /// 入口被刘海遮住时，用户可以通过访达再次打开设置。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showEditor()
        return true
    }

    private func showEditor() {
        guard let model else { return }
        frostBar?.close(animated: false, reason: "settings")
        if settings == nil { settings = SettingsWindowController(model: model) }
        settings?.show()
    }

    /// 保留上游的退出次序，先停止新移动，等临时图标复位和合成按键结束再退出。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, let frostBar else { return .terminateNow }
        model.mover.beginShutdown()
        guard model.mover.isBusy || frostBar.hasPendingWork else { return .terminateNow }
        FrostLog.app.notice("deferring termination until the in-flight move finishes")
        Task { @MainActor in
            let preparation = TerminationPreparation()
            Task { @MainActor in
                await frostBar.prepareForTermination()
                preparation.isFinished = true
            }
            let clock = ContinuousClock()
            let deadline = clock.now + Self.terminationGrace
            while !(preparation.isFinished && !model.mover.isBusy) {
                guard clock.now < deadline else {
                    FrostLog.app.error("terminating with a move still in progress")
                    break
                }
                try? await Task.sleep(for: Self.terminationPoll)
            }
            // Never exit between a synthetic mouse-down and its mouse-up / cursor restore (posting takes < 0.2 s).
            let postDeadline = clock.now + .seconds(1)
            while SyntheticEventGate.isPosting, clock.now < postDeadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private static let terminationGrace: Duration = .seconds(6)
    private static let terminationPoll: Duration = .milliseconds(20)
}

@MainActor
private final class TerminationPreparation {
    var isFinished = false
}
