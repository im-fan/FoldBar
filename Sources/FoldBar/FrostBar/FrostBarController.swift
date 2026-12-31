import AppKit
import FrostCore
import SwiftUI

enum FrostBarError: Error {
    /// The layout editor is open: the menu bar is in editing mode, so no click forwarding.
    case editing
    /// Frost's own control items can't be found.
    case controlsMissing
    case itemNotFound
    /// The item is still off screen after moving it out (e.g. the Visible section is full, or it's under the notch):
    /// a click would open in the wrong place.
    case notOnScreen
    /// The requested click or its required input capability is unavailable.
    case notAvailable
}

@MainActor
final class FrostBarController {
    let model: FrostBarModel

    let app: AppModel
    var panel: FrostBarPanel?
    private var hostingView: FrostBarHostingView?

    private(set) var isOpen = false
    private var monitors = EventMonitors()
    private var observers: [NSObjectProtocol] = []
    private var isPollingPermissions = false
    /// Incremented on every presentation; a leftover observation callback from an earlier presentation sees the
    /// mismatch and doesn't re-register (so repeated opens don't stack observation chains).
    private var presentation = 0
    private var openTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    var activationTask: Task<Void, Never>?
    var restoreRetryTask: Task<Void, Never>?
    /// Milestones of the click forward in progress, logged once the item has been clicked.
    var forwardTrace: ForwardTrace?
    static let restoreRetryDelay: Duration = .milliseconds(1500)
    /// The display setup when screen parameters last changed it (`DisplayConfiguration`).
    private var displayConfiguration = DisplayConfiguration.current
    /// Set when the item of a finished click forward must stop lingering in the Visible section (the Frost Bar
    /// reopens); quitting cancels the forward instead.
    var endLingerRequested = false
    private var requestedAt: ContinuousClock.Instant = .now
    private var shownAt: ContinuousClock.Instant?
    /// The Frost icon's predicted right edge (x, the same in CG and AppKit) while it still slides into place after a
    /// lingering item moved back for this open; the panel is anchored there until the slide is over.
    var returnAnchorMaxX: CGFloat?
    init(app: AppModel) {
        self.app = app
        model = FrostBarModel(app: app)

        let workspace = NSWorkspace.shared.notificationCenter
        app.mover.milestone = { [weak self] label, instant in self?.forwardTrace?.mark(label, at: instant) }
        observers.append(workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                guard FrostBarIconClick.closesOnSpaceChange(shownAt: self.shownAt, now: .now) else {
                    let phase = self.shownAt == nil ? "still opening" : "just appeared"
                    FrostLog.frostBar.notice("""
                        active Space changed while the Frost Bar is \(phase, privacy: .public); keeping it open (the \
                        panel is on every Space)
                        """)
                    return
                }
                self.close(animated: false, reason: "active Space changed")
            }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Ignore notifications that change nothing Frost depends on (the Dock changing size).
                guard let self else { return }
                let current = DisplayConfiguration.current
                guard current != self.displayConfiguration else { return }
                self.displayConfiguration = current
                self.close(animated: false, reason: "screen parameters changed")
            }
        })
        // Displays asleep, screen locked, another user's session: nobody can see the panel, so close it (which stops
        // live refresh: no more temporary expansions and captures). The user reopens it when back.
        observers.append(NotificationCenter.default.addObserver(
            forName: UserPresenceMonitor.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.app.presence.isAway, self.isOpen else { return }
                self.close(animated: false, reason: "user away")
            }
        })
    }

    /// The Frost icon's frame on each display (AppKit coordinates): the real window (on the active menu bar) plus
    /// replicas on other displays.
    var frostIconFrames: [CGRect] {
        let replicas = app.scanner.replicaIconFrames.values.map(ScreenCoordinates.appKitRect(fromCG:))
        return (app.sections.iconWindow.map { [$0.frame] } ?? []) + replicas
    }

    /// 同一时间只有一次转发。重新展开前先等临时移出的图标归位。
    func toggle() {
        if isOpen {
            let phase = shownAt.map { FrostBarIconClick.Phase.presented(at: $0) } ?? .opening(since: requestedAt)
            switch FrostBarIconClick.decide(phase: phase, option: false, showingAlwaysHidden: false, now: .now) {
            case .endStalledWait: activationTask?.cancel()
            case .close: close(reason: "toggle")
            default: break
            }
            return
        }
        requestedAt = .now
        model.notice = nil
        isOpen = true
        endLingerRequested = true
        hideTask?.cancel()
        openTask = Task { [weak self] in
            if let activation = self?.activationTask { await activation.value }
            guard !Task.isCancelled else { return }
            await self?.flushRestoreRetry()
            guard let self, isOpen, !Task.isCancelled else { return }
            await prepareLayout()
            guard isOpen, !Task.isCancelled else { return }
            guard app.scanner.isActive(), !app.sections.isEditing else {
                close(animated: false, reason: "needs settings")
                app.openSettings()
                return
            }
            app.sections.drawerOpen = true
            present()
        }
    }

    func close(animated: Bool = true, reason: StaticString) {
        guard isOpen else { return }
        FrostLog.frostBar.debug("抽屉收起 \(String(describing: reason), privacy: .public)")
        app.sections.drawerOpen = false
        model.hovered = nil
        isOpen = false
        shownAt = nil
        returnAnchorMaxX = nil
        openTask?.cancel()
        removeMonitors()
        if isPollingPermissions {
            isPollingPermissions = false
            app.permissions.stopPolling()
        }
        guard let panel, panel.isVisible else {
            model.setActive(false)
            return
        }
        withAnimation(animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeIn(duration: 0.11) : nil) { model.isPresented = false }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            if animated {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            }
            guard let self, !self.isOpen else { return }
            panel.orderOut(nil)
            self.model.setActive(false)
        }
    }

    /// Refreshes permissions, collapses the menu bar (if not collapsed), then rescans.
    private func prepareLayout() async {
        app.permissions.refresh()
        let sections = app.sections
        if sections.state != .collapsed, !sections.isEditing, !app.mover.isBusy {
            sections.setState(.collapsed)
            await sections.waitForSettle()
        }
        app.scanner.rescan()
    }

    private func present() {
        let panel = panel ?? makePanel()
        panel.setAccessibilityLabel(app.preferences.language.text("折栏抽屉", "FoldBar Drawer"))
        if !isPollingPermissions {
            isPollingPermissions = true
            app.permissions.startPolling()
        }
        hideTask?.cancel()
        model.setActive(true)
        model.isPresented = false
        reposition()
        panel.makeKeyAndOrderFront(nil)
        shownAt = .now
        installMonitors()
        presentation += 1
        trackContentSize(presentation)
        Task { @MainActor [weak self] in
            guard let self, self.isOpen else { return }
            withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.14)) { self.model.isPresented = true }
        }
    }

    private func makePanel() -> FrostBarPanel {
        let panel = FrostBarPanel()
        let actions = FrostBarActions(
            activate: { [weak self] item, click in self?.activate(item.windowID, click: click) })
        let hostingView = FrostBarHostingView(rootView: FrostBarView(model: model, actions: actions))
        // Provide only the ideal size; the controller sizes the hosting view and the window (below the Frost icon).
        hostingView.sizingOptions = [.intrinsicContentSize]
        // The content's size changed (called while SwiftUI updates, before the new content is drawn): resize the
        // window right away so frame and content change in the same frame. Never from a later run loop turn: the new
        // content would be drawn into the old frame first.
        hostingView.onIntrinsicSizeChange = { [weak self] in
            guard let self, self.isOpen else { return }
            self.reposition(allowShrink: false)
        }
        panel.contentView = hostingView
        panel.onCancel = { [weak self] in self?.close(reason: "Esc") }
        panel.onSecondaryClick = { [weak self] in
            guard let self, self.isOpen, !self.app.editor.isQuickMoving else { return false }
            guard let id = self.model.hovered, self.model.items.contains(where: { $0.windowID == id }) else {
                let hovered = self.model.hovered.map(String.init) ?? "none"
                FrostLog.frostBar.debug("right click in the Frost Bar but not on a tile (hovered: \(hovered, privacy: .public))")
                return false
            }
            self.activate(id, click: .secondary)
            return true
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen, !self.app.editor.isQuickMoving,
                      !self.app.sections.isTrackingCommandClick else { return }
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
                let key = NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"
                FrostLog.frostBar.notice("""
                    Frost Bar resigned key (frontmost app \(front, privacy: .public), Frost key window \
                    \(key, privacy: .public))
                    """)
                guard FrostBarIconClick.closesOnResignKey(shownAt: self.shownAt, now: .now) else {
                    let phase = self.shownAt == nil ? "while still opening" : "right after appearing"
                    FrostLog.frostBar.notice("""
                        keeping the Frost Bar open: it resigned key \(phase, privacy: .public), before the user \
                        could have switched away
                        """)
                    return
                }
                self.close(reason: "panel resigned key")
            }
        })
        self.panel = panel
        self.hostingView = hostingView
        return panel
    }

    // MARK: - Positioning

    /// Places the panel by its content size: right edge aligned with the Frost icon's right edge, dropping down (at
    /// least 8 pt from the visible area's sides), top edge 6 pt below the menu bar. The panel follows the system
    /// appearance; monochrome glyphs are tinted for the glass's actual brightness (see `FrostBarState.templates`).
    ///
    /// Size changes while the panel is visible (`allowShrink == false`, called synchronously when SwiftUI reports a new
    /// content size, before drawing it): growing is applied at once, with implicit animations disabled, so the window
    /// frame and the content change in the same frame. Shrinking waits until the content has finished animating
    /// (`shrinkDelay`): the content is pinned to the window's top-trailing corner (`TopTrailingPin`), so the leftover
    /// margin is invisible, and a section that fades out keeps its room until it's gone.
    ///
    /// Multiple displays: the icon window is the real window, always on the display with the active menu bar. Clicking
    /// the snowflake on a screen makes that screen's menu bar active (the real window has already moved there before
    /// the click is handled; if the click never reaches the button, `SectionController` replays it, see
    /// `ReplicaClickDetector`). So the panel opens below the clicked screen's snowflake, and forwarded menus open on
    /// that screen too.
    private func reposition(allowShrink: Bool = true) {
        guard let panel, let hostingView else { return }
        // 原件移动期间入口的屏幕位置也可能变化。等最终分组发布后再调整抽屉位置。
        guard !panel.isVisible || !app.editor.isQuickMoving else { return }
        let iconWindow = app.sections.iconWindow
        guard let screen = iconWindow?.screen ?? NSScreen.screens.first else { return }
        let iconFrame = iconWindow?.frame
        let menuBarHeight = PanelPlacement.menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                                         fallback: iconFrame?.height ?? 24)
        let maxWidth = PanelPlacement.maxContentWidth(visibleFrame: screen.visibleFrame)
        let maxHeight = PanelPlacement.maxContentHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                                        menuBarHeight: menuBarHeight)
        if model.maxWidth != maxWidth { model.maxWidth = maxWidth }
        if model.maxHeight != maxHeight { model.maxHeight = maxHeight }
        let content = Self.contentSize(of: hostingView)
        var size = content
        if allowShrink {
            shrinkTask?.cancel()
            shrinkTask = nil
        } else if panel.isVisible {
            size = CGSize(width: max(size.width, panel.frame.width), height: max(size.height, panel.frame.height))
            if size != content { scheduleShrink() }
        }
        let frame = PanelPlacement.frame(size: size, inset: FrostBarMetrics.inset, topInset: FrostBarMetrics.topInset,
                                         anchorMaxX: returnAnchorMaxX ?? iconFrame?.maxX ?? screen.visibleFrame.maxX,
                                         screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                         menuBarHeight: menuBarHeight)
        guard panel.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            // The resize can happen inside an animated SwiftUI update (⌥-click shows the Always Hidden section): keep
            // the window's new bounds out of that animation.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { panel.setFrame(frame, display: false) }
        }
        CATransaction.commit()
    }

    /// The SwiftUI content's size (its ideal size).
    private static func contentSize(of hostingView: NSView) -> CGSize {
        let size = hostingView.intrinsicContentSize
        guard size.width != NSView.noIntrinsicMetric, size.height != NSView.noIntrinsicMetric else {
            return hostingView.fittingSize
        }
        return size
    }

    /// Shrinks the window to the content once the content has stopped changing (see `reposition`).
    private func scheduleShrink() {
        shrinkTask?.cancel()
        shrinkTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.shrinkDelay) } catch { return }
            guard let self, self.isOpen else { return }
            self.shrinkTask = nil
            self.reposition(allowShrink: true)
        }
    }

    private var shrinkTask: Task<Void, Never>?
    /// 等图标换组和抽屉显示动画结束后再缩小窗口。
    private static let shrinkDelay: Duration = .milliseconds(400)

    /// Repositions when the content (icons, screenshots, state) changes, even if the size doesn't (e.g. only the ⌥
    /// state or a screenshot changed; also catches a screen change). Size changes themselves are applied right away
    /// through `FrostBarHostingView.onIntrinsicSizeChange`.
    private func trackContentSize(_ presentation: Int) {
        withObservationTracking {
            _ = model.items
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isOpen, self.presentation == presentation else { return }
                self.reposition(allowShrink: false)
                self.trackContentSize(presentation)
            }
        }
    }

    // MARK: - Close on outside click

    private func installMonitors() {
        removeMonitors()
        monitors.add(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            // Clicks in other apps (not Frost's own synthetic events: a new item placed meanwhile, see
            // `NewItemPlacer`).
            global: { [weak self] event in
                guard !SyntheticEvents.isPostedByFrost(event) else {
                    FrostLog.frostBar.debug("ignoring Frost's own synthetic mouse event")
                    return
                }
                // On macOS 27 the system owns the menu bar, so even the snowflake's mouse-down reaches the
                // global monitor. Leave a plain left click to its action, as the local monitor does on 26;
                // closing here would make the subsequent mouse-up open the panel again.
                if let self, self.app.backend == .accessibility, event.type == .leftMouseDown,
                   !event.modifierFlags.contains(.control),
                   self.frostIconFrames.contains(where: { $0.contains(event.screenLocation) }) {
                    return
                }
                // ⌘ 单击可管理的顶部图标时保留抽屉，收纳完成后直接显示新图标。
                if self?.app.sections.commandClickTarget(event) != nil { return }
                self?.close(reason: "click outside (other app)")
            },
            // Clicks in Frost's own windows (settings, onboarding, status items).
            local: { [weak self] event in self?.handleLocalMouseDown(event) })
    }

    private func handleLocalMouseDown(_ event: NSEvent) {
        guard isOpen, event.window !== panel, !SyntheticEvents.isPostedByFrost(event) else { return }
        // A left click on the Frost icon is handled by `toggle` (close or switch ⌥); closing here first would make
        // it reopen immediately.
        if event.window === app.sections.iconWindow, event.type == .leftMouseDown,
           !event.modifierFlags.contains(.control) {
            return
        }
        close(reason: "click outside (Frost window)")
    }

    private func removeMonitors() {
        monitors.removeAll()
    }
}
