import AppKit
import FrostCore
import Observation

/// Aggregates app-level state and services, and hosts navigation callbacks (no-ops until wired up).
@Observable
@MainActor
final class AppModel {
    /// 只在已适配的平台启动菜单栏管理。
    let backend: MenuBarBackend

    /// Whether Frost manages the menu bar at all in this process.
    var isMenuBarSupported: Bool { backend.managesMenuBar }
    let preferences: Preferences
    let updates = UpdateChecker()
    let permissions: PermissionsService
    let scanner: MenuBarItemScanner
    let mover: ItemMover
    let sections: SectionController
    /// Whether the user is at the Mac (display sleep, screen lock, session switch).
    let presence: UserPresenceMonitor
    @ObservationIgnored let newItems: NewItemPlacer

    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var closeDrawer: () -> Void = {}
    @ObservationIgnored var toggleFrostBar: () -> Void = {}
    /// 整理窗口与抽屉互斥显示，沿用同一套身份校验、拖动事务和上次邻居记录。
    @ObservationIgnored lazy var editor = LayoutEditorModel(model: self)
    @ObservationIgnored var yieldLayoutEditor: () -> Void = {}
    @ObservationIgnored private var scanning = false

    init(backend: MenuBarBackend) {
        self.backend = backend
        preferences = Preferences()
        permissions = PermissionsService()
        scanner = MenuBarItemScanner(source: backend == .accessibility ? .accessibility : .windowList)
        mover = ItemMover(scanner: scanner)
        // macOS 27 has no per-item windows and no `0x33` routing, so a move ⌘-drags the item itself from its own
        // verified center (`ItemMover.Mechanism.directOnTarget`); the order and geometry come from Accessibility.
        mover.mechanism = backend == .accessibility ? .directOnTarget : .windowIDRouting
        sections = SectionController(preferences: preferences, permissions: permissions, scanner: scanner,
                                     backend: backend)
        presence = UserPresenceMonitor()
        // The window-based new-item placement and section keeping are 26-only. On 27 the same memory backs
        // user-requested layout moves, recovery of Frost's interrupted forwards, moving relaunched icons back into
        // their arranged sections and giving new apps' icons a section (`ArrangedSectionKeeper`).
        newItems = NewItemPlacer(scanner: scanner, mover: mover, sections: sections, permissions: permissions,
                                 preferences: preferences, presence: presence,
                                 canMoveItems: backend == .windowList)
        sections.model = self
        scanner.isActive = { [weak permissions, weak presence] in
            permissions?.canManageItems == true && presence?.isAway == false
        }
        mover.controlWindows = { [weak sections] in sections?.controlWindows }
        mover.syntheticDragActive = { [weak sections] active in sections?.suppressIconHighlight(active) }
        scanner.controlFrames = { [weak sections] in sections?.controlFrames }
        // macOS 27: Frost's own items are the only ones with windows, so the scanner is told where they are.
        scanner.ownItems = { [weak sections] in sections?.ownItems() ?? [] }
        mover.axItems = { [weak scanner] in scanner?.items ?? [] }
        mover.axRefresh = { [weak scanner] in await scanner?.refreshOwnership() }
    }

    /// Last revealed order on macOS 27, before overflow leaves stale AX frames.
    @ObservationIgnored private var accessibilityOrder: [CGWindowID] = []

    /// Save only while revealed: overflowed items keep old frames, which must not reorder the panel after collapse.
    func rememberAccessibilityOrder() {
        guard backend == .accessibility else { return }
        accessibilityOrder = scanner.items.sorted { ($0.frame.minX, $0.windowID) < ($1.frame.minX, $1.windowID) }
            .map(\.windowID)
    }

    /// Menu bar items in each of the three sections (left to right). Empty when the Frost control items are missing.
    var layout: MenuBarLayout {
        guard let controls = sections.controlWindows else { return [:] }
        guard backend == .accessibility else {
            return SectionAssigner.layout(of: scanner.items, controls: controls)
        }
        // macOS 27: the sections are what the user arranged (`ArrangedLayout`, from `ItemMemoryStore`), not
        // something read from the bar — see that type for why geometry cannot answer this.
        let own = Set(sections.ownItems().map { AXMenuBarInventory.ownWindowID(autosaveName: $0.autosaveName) })
        return ArrangedLayout.layout(of: scanner.items, own: own,
                                     order: sections.usesLiveAccessibilityOrder ? [] : accessibilityOrder,
                                     remembered: { [newItems] in newItems.rememberedSection(of: $0) })
    }


    /// 面板、角标和点击转发只使用已收纳的原件。26 还要等原窗口确实从屏幕消失。
    var drawerItems: [MenuBarItem] {
        layout.drawerItems.filter { $0.canArrange && (backend == .accessibility || !$0.isOnScreen) }
    }

    func start() {
        guard isMenuBarSupported else {
            sections.installNoticeOnly()
            return
        }
        presence.start()
        sections.install()
        observeAccess()
    }

    /// 权限撤销时立刻缩回分隔项，避免失去抽屉后原图标仍然藏着。
    private func observeAccess() {
        let authorized = withObservationTracking {
            permissions.canManageItems && !presence.isAway
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAccess() }
        }
        if authorized && !scanning {
            scanning = true
            scanner.start()
            newItems.start()
        } else if authorized {
            scanner.scheduleRescan(after: .zero, refreshOwnership: true)
        }
        if !authorized { closeDrawer() }
        sections.setState(.collapsed)
        if authorized { sections.schedulePlacement() }
    }
}
