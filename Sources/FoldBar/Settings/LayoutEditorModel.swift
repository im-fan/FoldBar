import AppKit
import FrostCore
import Observation
import ServiceManagement

@Observable
@MainActor
final class LayoutEditorModel {
    enum Phase: Equatable {
        case needsPermission
        case loading
        /// `scanner.status == .noWindows`: CGWindowList returned no menu bar windows.
        case noWindows
        /// Frost's own separators can't be found (`AppModel.layout` is empty).
        case controlsMissing
        case ready

        /// The menu bar can't be read / the separators can't be found: the editor retries automatically.
        var isFailure: Bool { self == .noWindows || self == .controlsMissing }
    }

    @ObservationIgnored private unowned let model: AppModel

    var hoveredItem: CGWindowID?
    var pendingID: CGWindowID? { pending?.id }
    /// 编辑窗口的操作错误在三秒后清除。
    private var errorText: ((AppLanguage) -> String)?
    var errorMessage: String? { errorText?(model.preferences.language) }
    /// The session of the full refresh in progress (nil = none). Never two concurrent full refreshes in one session.
    private var fullRefreshSession: Int?
    /// A move transaction (Frost Bar click forwarding / move back) was running at activation: editing starts only
    /// after it ends, with a loading state meanwhile.
    private(set) var isWaitingForMover = false

    /// The last displayed layout (before editing, a snapshot taken while collapsed); keeps off-screen items in their
    /// sections, see `LayoutReconciler`.
    private var previous: MenuBarLayout = [:]
    /// 一个会话只执行一次拖动，系统确认前用目标位置预览，失败时恢复扫描结果。
    private var pending: OptimisticMove?

    private struct OptimisticMove {
        let id: CGWindowID
        let identity: ItemIdentity
        var section: MenuBarSection
        var index: Int
    }

    /// 一次快捷换组的目标与移动前的抽屉列表。实际分组仍由系统落位后的扫描结果决定。
    struct QuickMove {
        let itemID: CGWindowID
        let drawerItems: [MenuBarItem]
    }

    private var editorVisible = false
    private(set) var quickMove: QuickMove?
    var isQuickMoving: Bool { quickMove != nil }
    var isActive: Bool { editorVisible || isQuickMoving }
    /// This activation has entered editing and the menu bar has settled (a full refresh before that would read a menu
    /// bar that is still rearranging).
    private(set) var hasSettled = false
    /// Incremented on each activation; async completions compare it with their captured value to discard results
    /// from an earlier session.
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Waits for Accessibility while the tab is visible without it.
    @ObservationIgnored private var permissionTask: Task<Void, Never>?
    @ObservationIgnored private var endEditingTask: Task<Void, Never>?
    @ObservationIgnored private var errorTask: Task<Void, Never>?
    init(model: AppModel) {
        self.model = model
    }

    /// 拖动令牌仅在当前窗口会话有效。外部文本和过期窗口 ID 不触发系统拖动。
    private var dragKey = UUID().uuidString
    func token(for item: MenuBarItem) -> String { "\(dragKey)-\(item.id)-\(item.pid ?? 0)" }

    func canMove(_ item: MenuBarItem) -> Bool {
        guard item.canArrange, let identity = item.identity, item.pid != getpid(),
              let controls = model.sections.controlWindows, !controls.all.contains(item.id) else { return false }
        return model.scanner.items.filter { $0.identity == identity }.count == 1
    }

    /// 跨组和组内拖动共用插入点计算，内核的两个隐藏区在界面上连续显示。
    func receive(_ payload: String, drawer: Bool, dropX: CGFloat) async {
        let snapshot = layout
        let items = drawer ? snapshot.drawerItems : snapshot.menuBarApps
        guard let item = snapshot.values.joined().first(where: { token(for: $0) == payload }),
              canMove(item), pending == nil else { return }
        let mids = items.indices.map { CGFloat($0) * 80 + 38 }
        let index = InsertionIndex.compute(dropX: dropX, tileMidXs: mids,
                                            draggedIndex: items.firstIndex { $0.id == item.id })
        await move(item, drawer: drawer, index: index)
    }

    private var previousNeighbor = [ItemIdentity: ItemIdentity]()
    /// 点按移回时优先放在上一次的邻居前。拖动时以明确的落点为准。
    func move(_ item: MenuBarItem, drawer: Bool, index: Int? = nil) async {
        let snapshot = layout
        let visible = snapshot[.visible, default: []]
        // 点按只允许从另一组移入。拖放已核对当前会话令牌，且允许同组排序。
        if index == nil {
            let source = drawer ? visible : snapshot.drawerItems
            guard source.contains(where: { $0.id == item.id && $0.identity == item.identity && $0.pid == item.pid }) else {
                if isQuickMoving { showError { $0.text("图标已变化，请重新选择。", "Icon changed. Select it again.") } }
                return
            }
        }
        if drawer {
            let left = snapshot[.alwaysHidden, default: []].filter { $0.id != item.id }.count
            let slot = index ?? snapshot.drawerItems.count
            await drop(item.id, into: slot < left ? .alwaysHidden : .hidden, at: slot < left ? slot : slot - left,
                       groupOnly: index == nil && model.preferences.enabled)
        } else {
            let neighbor = item.identity.flatMap { previousNeighbor[$0] }
            let slot = neighbor.flatMap { key in visible.firstIndex { $0.identity == key } }
            await drop(item.id, into: .visible, at: index ?? slot ?? 0,
                       groupOnly: index == nil && model.preferences.enabled)
        }
    }

    private var lastMove: OptimisticMove?
    var canUndo: Bool { pending == nil && lastMove != nil }

    /// 只撤销本次编辑中上一次成功的移动，避免重启后错误复用窗口 ID。
    func undo() async {
        guard let move = lastMove, canUndo else { return }
        guard model.scanner.items.contains(where: { $0.id == move.id && $0.identity == move.identity }) else {
            lastMove = nil
            showError { $0.text("原图标已退出或被替换，无法撤销。", "The original icon is no longer available.") }
            return
        }
        lastMove = nil
        await drop(move.id, into: move.section, at: move.index)
        lastMove = nil
    }

    /// 普通抽屉和真实菜单栏的快捷操作共用换组事务。无需展开编辑器或启动轮询。
    func commandMove(_ item: MenuBarItem, intoDrawer: Bool) async {
        guard model.preferences.enabled, model.scanner.isActive(), !isQuickMoving, pending == nil,
              !model.mover.isBusy, model.sections.state == .collapsed else { return }
        if editorVisible {
            await move(item, drawer: intoDrawer)
            return
        }
        let drawerItems = model.drawerItems
        model.scanner.rescan()
        // 全屏菜单栏自动隐藏时先验证原件身份，实际所属分组在菜单栏显示后由 move 再检查。
        guard let item = model.scanner.items.first(where: {
            $0.id == item.id && $0.pid == item.pid && $0.identity == item.identity
        }), canMove(item) else {
            showError { $0.text("图标已变化，请重新选择。", "Icon changed. Select it again.") }
            return
        }
        errorTask?.cancel()
        errorText = nil
        quickMove = QuickMove(itemID: item.id, drawerItems: drawerItems)
        defer {
            quickMove = nil
            lastMove = nil
            previous = [:]
            // 快捷操作中打开设置时，等原件落位再进入正常编辑会话。
            if editorVisible { activate() }
        }
        if intoDrawer {
            await move(item, drawer: true)
        } else {
            let shown = await model.sections.withVisibleMenuBar {
                await self.move(item, drawer: false)
            }
            if !shown { showError { $0.revealBar } }
        }
    }

    func setEditorVisible(_ visible: Bool) {
        let active = visible && model.isMenuBarSupported
        guard active != editorVisible else { return }
        editorVisible = active
        guard !isQuickMoving else { return }
        if active { activate() } else { deactivate() }
    }

    /// The Settings window became key (user switched back from another app): apps may have launched / quit or icons
    /// changed meanwhile, so do one full refresh.
    func windowDidBecomeKey() {
        // 登录项独立于辅助功能权限。首次打开或从系统设置返回时都读取实际状态。
        loginStatus = SMAppService.mainApp.status
        guard isActive, hasSettled else { return }
        Task { await fullRefresh() }
    }

    private func activate() {
        dragKey = UUID().uuidString
        // Assigned only when they change: every assignment redraws the editor, in the middle of the tab switch.
        if hasSettled { hasSettled = false }
        session += 1
        let permissions = model.permissions
        permissions.refresh()
        permissions.startPolling()
        // Without Accessibility there is nothing to edit (the tab only explains how to grant it): leave the menu bar
        // alone, and start once the permission arrives while the tab is still visible.
        guard permissions.canManageItems else {
            permissionTask?.cancel()
            permissionTask = Task { [weak self] in
                while let self, self.isActive, !self.model.permissions.canManageItems {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
                guard let self, self.isActive, !Task.isCancelled else { return }
                self.beginSession()
            }
            return
        }
        beginSession()
    }

    /// Enters editing and starts the refresh loop (the permission to manage items is there).
    private func beginSession() {

        endEditingTask?.cancel()
        endEditingTask = nil
        // The Frost Bar's click forwarding (move out -> click -> move back) is a move transaction whose move back must
        // happen collapsed: entering editing now would make it run in editing state (positions possibly under the
        // notch, unreliable). As `deactivate` waits for transactions before collapsing, wait for it to end first.
        let deferEditing = !model.sections.isEditing && model.mover.isBusy
        if !model.sections.isEditing, !deferEditing { enterEditing() }
        if isWaitingForMover != deferEditing { isWaitingForMover = deferEditing }

        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            if deferEditing {
                while self?.model.mover.isBusy == true {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                guard let self, self.isActive, !Task.isCancelled else { return }
                // No suspension point between this and the isBusy check: no new transaction can start in between.
                if !self.model.sections.isEditing { self.enterEditing() }
                self.isWaitingForMover = false
            }
            // After beginEditing the separators narrow and items rearrange; wait for frames to settle before a full refresh.
            await self?.model.sections.waitForSettle()
            guard let self, self.isActive, !Task.isCancelled else { return }
            await self.fullRefresh()
            guard self.isActive, !Task.isCancelled else { return }
            self.hasSettled = true
            while !Task.isCancelled, self.isActive {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard self.pending == nil, !self.model.mover.isBusy else { continue }
                self.model.scanner.rescan()
                if self.phase.isFailure { await self.fullRefresh() } else { self.commitLayout() }
            }
        }
    }

    private func enterEditing() {
        model.scanner.rescan()
        previous = model.layout
        model.sections.beginEditing()
    }

    private func deactivate() {
        hoveredItem = nil
        hasSettled = false
        isWaitingForMover = false
        refreshTask?.cancel()
        refreshTask = nil
        permissionTask?.cancel()
        permissionTask = nil
        model.permissions.stopPolling()
        pending = nil
        previous = [:]
        errorTask?.cancel()
        errorText = nil
        lastMove = nil

        guard model.sections.isEditing else { return }
        let mover = model.mover
        endEditingTask?.cancel()
        endEditingTask = Task { [weak self] in
            // Ending editing during a move collapses the menu bar and shifts the destination: collapse after the
            // transaction ends.
            while mover.isBusy {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard let self, !self.isActive, !Task.isCancelled else { return }
            self.model.sections.endEditing()
            self.endEditingTask = nil
        }
    }

    // MARK: - Derived state

    var phase: Phase {
        // Accessibility is enough; without Screen Recording tiles show app icons (`ItemFallbackAppearance`).
        if !model.permissions.canManageItems { return .needsPermission }
        if isWaitingForMover { return .loading }
        switch model.scanner.status {
        case .notScanned: return .loading
        case .noWindows: return .noWindows
        case .ok:
            // Until the menu bar has settled after entering editing the snapshot is shown (`layout`), so the rescans of
            // the menu bar rearranging mustn't redraw the editor.
            if !hasSettled, !previous.isEmpty { return .ready }
            if model.layout.isEmpty { return .controlsMissing }
            // On macOS 27, `ArrangedLayout.layout` always returns all three section keys even when Accessibility read
            // no readable third-party icons (e.g. macOS 27.3 System & App Protection Override set to Choose Apps with
            // no menu bar apps selected): explain why instead of showing three empty bands.
            if model.backend == .accessibility, model.layout.values.allSatisfy(\.isEmpty) { return .noWindows }
            return .ready
        }
    }

    /// The layout the editor shows: the live layout merged with `previous` (off-screen items keep their sections),
    /// with in-flight drops applied on top.
    var layout: MenuBarLayout {
        // Until the menu bar has settled after entering editing, live positions are transient: while the separators
        // shrink, the system briefly places items on the other side of a separator (on a notched Mac the first
        // hidden item was classified Always Hidden for ~0.4 s and visibly slid there and back). Show the snapshot
        // taken before editing until then.
        // macOS 27: `model.layout` is already the arrangement the user set (read from the item memory, not from
        // separator geometry), so it needs no reconciling — the sections are what Frost was told, and merging them
        // with a snapshot taken from positions would put icons back into bands the user moved them out of.
        var layout = model.backend == .accessibility || model.preferences.enabled
            ? model.layout
            : (hasSettled || previous.isEmpty
                ? LayoutReconciler.reconcile(live: model.layout, previous: previous,
                                             separatorsOnScreen: separatorsOnScreen)
                : previous)
        guard !layout.isEmpty else { return layout }
        layout = model.newItems.configuredLayout(layout)
        if let move = pending {
            layout = LayoutReconciler.moving(move.id, to: move.section, at: move.index, in: layout)
        }
        return layout
    }

    /// 未归属的窗口继续参与底层定位，不生成不可操作的问号卡片。
    var unresolvedCount: Int {
        model.layout.values.joined().filter { $0.bundleID == nil }.count
    }

    func refreshItems() async { await fullRefresh() }

    /// Whether both of Frost's separators are on screen. While editing on a crowded notched display one of them can
    /// be squeezed under the notch; live sections are then classified against a separator that isn't where it really
    /// is, so the editor keeps the collapsed snapshot's sections (see `LayoutReconciler`).
    private var separatorsOnScreen: Bool {
        guard let controls = model.sections.controlWindows else { return true }
        let items = model.scanner.items
        return [controls.hiddenSeparator, controls.alwaysHiddenSeparator].allSatisfy { id in
            items.first { $0.windowID == id }?.isOnScreen ?? true
        }
    }

    private func fullRefresh() async {
        let session = session
        guard isActive, fullRefreshSession != session, pending == nil, !model.mover.isBusy else { return }
        fullRefreshSession = session
        defer { if fullRefreshSession == session { fullRefreshSession = nil } }
        model.permissions.refresh()
        await model.scanner.refreshOwnership()
        // The editor closed, a new session started, or a drop began during the read: don't modify state (the drop
        // refreshes when done).
        guard self.session == session, isActive, pending == nil else { return }
        commitLayout()
    }

    private func commitLayout() {
        // 启用后 macOS 26 的分隔线保持收起，屏幕外窗口的真实顺序已可用。
        guard !model.preferences.enabled else { return }
        let reconciled = LayoutReconciler.reconcile(live: model.layout, previous: previous,
                                                    separatorsOnScreen: separatorsOnScreen)
        guard !reconciled.isEmpty, Self.ids(reconciled) != Self.ids(previous) else { return }
        previous = reconciled
    }

    private static func ids(_ layout: MenuBarLayout) -> [MenuBarSection: [CGWindowID]] {
        layout.mapValues { $0.map(\.windowID) }
    }

    // MARK: - Drag and drop

    /// 只有唯一、可操作且仍在清单中的状态项才能发起跨应用拖动。
    private func drop(_ windowID: CGWindowID, into section: MenuBarSection, at index: Int,
                      groupOnly: Bool = false) async {
        guard isActive, hasSettled || isQuickMoving, pending == nil, model.permissions.canManageItems,
              !isWaitingForMover, let controls = model.sections.controlWindows else { return }
        let layout = layout
        guard let item = layout.values.joined().first(where: { $0.windowID == windowID }),
              canMove(item), let identity = item.identity,
              let destination = DropResolver.destination(dragging: item, to: section, index: index,
                                                         layout: layout, controls: controls)
        else { return }

        // 初次确认前，抽屉预览里的项目可能仍在真实菜单栏。用户点回顶部时
        // 直接保存常驻选择，不向系统发送一次没有必要的拖动。
        if model.backend == .windowList, section == .visible, layout.drawerItems.contains(where: { $0.id == windowID }),
           model.layout[.visible, default: []].contains(where: { $0.id == windowID }),
           model.newItems.rememberedSection(of: item) == nil, index == 0,
           let original = layout[.hidden, default: []].firstIndex(where: { $0.id == windowID }) {
            model.newItems.recordDrop(item, in: .visible)
            lastMove = OptimisticMove(id: windowID, identity: identity, section: .hidden, index: original)
            return
        }
        pending = OptimisticMove(id: windowID, identity: identity, section: section, index: index)
        await performMove(item, to: destination, section: section, index: index, layout: layout,
                          session: session, groupOnly: groupOnly)
    }

    /// 等待拖放真正结束，独占移动事务，成功后才更新分组和撤销记录。
    private func performMove(_ item: MenuBarItem, to destination: MoveDestination, section: MenuBarSection,
                             index: Int, layout: MenuBarLayout, session: Int, groupOnly: Bool) async {
        let windowID = item.windowID
        var landed = section
        let mover = model.mover
        // The drop arrives while AppKit is still ending the drag session: start the ⌘-drag only once it has.
        if !groupOnly { await Self.waitForDragSessionToEnd() }
        // Another move transaction is running, or the user holds a mouse button (e.g. already dragging the next tile: a
        // ⌘-drag must never start then): wait (no suspension point between here and `transaction` below, so no new
        // transaction can slip in).
        while mover.isBusy || UserMouseButtons.isAnyHeld, self.session == session, isActive {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard self.session == session, isActive else { return }

        // If the dragged item or the target is under the notch (doesn't fit in editing state), positions are
        // unreliable: collapse the menu bar temporarily during the move.
        model.permissions.refresh()
        guard model.scanner.isActive(), let identity = item.identity,
              model.scanner.items.contains(where: { $0.id == windowID && $0.pid == item.pid && $0.identity == identity }) else {
            pending = nil
            showError { $0.text("图标或权限已变化，请重新选择。", "Icon or access changed. Select the icon again.") }
            return
        }
        let live = model.scanner.items
        let involved = [windowID, destination.targetWindowID].compactMap { id in live.first { $0.windowID == id } }
        let needsCollapse = involved.contains { !$0.isOnScreen }
        let sections = model.sections
        var succeeded = false
        do {
            try await mover.transaction {
                if sections.backend == .accessibility {
                    // macOS 27: the ⌘-drag starts on the item itself, so it has to be drawn — a hidden item keeps
                    // reporting the frame it had before it left the bar. Everything is revealed for the duration of
                    // the move (and the destination is computed against what the user sees), then the section state
                    // is restored.
                    try await sections.revealingForMove {
                        // The remembered arrangement is what the user dropped into, so the same drop is resolved
                        // again against it — with the item frames just refreshed, so the neighbour it names is the
                        // one the bar has now. Resolving against separator geometry instead would put the icon next
                        // to a band the user never saw (`AppModel.layout` on 27 is the arrangement, not the bar).
                        await model.scanner.refreshOwnership()
                        guard let controls = sections.controlWindows,
                              model.scanner.items.contains(where: { $0.id == windowID && $0.identity == identity })
                        else { throw ItemMoveError.didNotMove }
                        var live = DropResolver.destination(dragging: item, to: section, index: index,
                                                            layout: model.layout, controls: controls)
                        // Appending to a *populated* band: `DropResolver` falls back to the section's separator,
                        // which macOS 27 re-places wherever it fits, so the icon would land before the divider and
                        // appear at the front of the band instead of its end. There the end of the band is its last
                        // icon (`ArrangedLayout` is the arrangement, not the separator geometry).
                        if case .leftOf(let target)? = live,
                           target == controls.hiddenSeparator || target == controls.alwaysHiddenSeparator,
                           let last = model.layout[section, default: []].filter(\.isMovable).last,
                           last.windowID != item.windowID {
                            live = .rightOf(last.windowID)
                        }
                        guard let live else {
                            FrostLog.layout.notice("drop of \(windowID) needs no move in the revealed bar")
                            return
                        }
                        try await mover.move(windowID, to: live)
                    }
                } else if groupOnly && section == .visible {
                    try await mover.moveToMenuBar(item, near: destination)
                } else if groupOnly {
                    landed = try await sections.moveIntoDrawer(item, using: mover)
                } else if needsCollapse {
                    try await sections.whileCollapsedForMove { try await mover.move(windowID, to: destination) }
                } else {
                    try await mover.move(windowID, to: destination)
                }
            }
            succeeded = true
        } catch ItemMoveError.shuttingDown {
            // Frost is quitting: the queued drop is simply not performed.
        } catch {
            // Any other failure (cancellation included) puts the tile back where it was: always say so.
            FrostLog.layout.error("drop of \(windowID) failed: \(error, privacy: .public)")
            if self.session == session, isActive {
                if error as? ItemMoveError == .frostIconUnavailable {
                    showError { $0.revealBar }
                } else {
                    showError { language in
                        let name = item.displayName(language)
                        return language.text("未能移动「\(name)」，请重试。", "Couldn’t move \(name). Try again.")
                    }
                }
            }
        }
        // Keep it in this section when its app or Frost relaunches (`SectionKeeper`). Recorded even when the editor
        // closed during the move (Settings closed or the tab switched right after the drop): the item did move, and
        // the section memory never sees Frost's own moves as the user's, so without this the next launch would move
        // it back to the section it came from.
        if succeeded { model.newItems.recordDrop(item, in: landed) }
        // The editor closed (or reopened as a new session): don't modify state.
        guard self.session == session, isActive else { return }
        if succeeded {
            // Move confirmed: the item stays where the user dropped it (even if it's still under the notch and its
            // live position is unreliable). `index` was computed against the layout shown at drop time (`layout`,
            // including new items not in `previous`, the live order, and earlier queued drops), so apply it to that
            // layout rather than `previous`.
            if let source = layout.first(where: { $0.value.contains(where: { $0.id == windowID }) }),
               let slot = source.value.firstIndex(where: { $0.id == windowID }) {
                if source.key == .visible, section != .visible {
                    previousNeighbor[identity] = source.value.dropFirst(slot + 1).first?.identity
                }
                lastMove = OptimisticMove(id: windowID, identity: identity, section: source.key, index: slot)
            }
            // 避免将其他尚未移动的预览项记成物理位置，导致刘海下的图标被分错组。
            previous = LayoutReconciler.moving(windowID, to: landed, at: index, in: previous)
            if model.backend == .accessibility, !(await sections.alignAccessibilityBoundaries()) {
                showError { $0.text("分组已保存，分隔线未对齐。请用「显示全部」检查。",
                                    "Group saved. Check the dividers using Show All.") }
            }
        }
        guard self.session == session, isActive else { return }
        pending = nil
        model.scanner.rescan()
        commitLayout()
    }

    /// Waits until the drag session that delivered a drop has fully ended: the mouse button is up and AppKit's drag
    /// image window is gone, plus a short grace (at most `dragEndTimeout` in all). `performDrop` runs while the session
    /// is still ending; ⌘-drag events posted then keep the drag image hanging over the drop spot for up to a second.
    private static func waitForDragSessionToEnd() async {
        let clock = ContinuousClock()
        let deadline = clock.now + dragEndTimeout
        while clock.now < deadline, UserMouseButtons.isAnyHeld || isDragImageOnScreen() {
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: dragEndGrace)
    }

    private static let dragEndTimeout: Duration = .milliseconds(1500)
    private static let dragEndGrace: Duration = .milliseconds(50)

    /// Whether one of Frost's windows is on screen at the dragging level or above (AppKit's drag image window).
    private static func isDragImageOnScreen() -> Bool {
        let pid = ProcessInfo.processInfo.processIdentifier
        let level = Int(CGWindowLevelForKey(.draggingWindow))
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid
                && (window[kCGWindowLayer as String] as? Int ?? 0) >= level
        }
    }

    private func showError(_ message: @escaping (AppLanguage) -> String) {
        errorText = message
        errorTask?.cancel()
        errorTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.errorText = nil
        }
    }

    // MARK: - Login item

    private(set) var loginStatus: SMAppService.Status = .notRegistered

    /// 仅响应用户切换。待批准的登录项已经注册，直接引导用户到系统设置确认。
    func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        defer { loginStatus = service.status }
        do {
            if !enabled {
                try service.unregister()
            } else if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else {
                try service.register()
            }
        } catch {
            if service.status != .requiresApproval {
                showError { $0.text("未能更改启动设置，请检查系统登录项。", "Couldn’t update Login Items. Check System Settings.") }
            }
        }
    }

    // MARK: - Permissions

    func grantAccessibility() {
        model.permissions.requestAccessibility()
    }

    func openAccessibilitySettings() {
        model.permissions.openAccessibilitySettings(usePrivacyOverview: RunningOS.usesSystemProtectionOverride)
    }
}
