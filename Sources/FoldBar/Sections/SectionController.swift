import AppKit
import FrostCore
import Observation

/// 折栏的菜单栏入口和分隔线。两条物理隐藏带共用一个抽屉，按 Option 可临时显示原件。
@Observable
@MainActor
final class SectionController {
    typealias State = SectionState

    private(set) var state: State = .collapsed
    private(set) var isEditing = false
    /// Temporarily collapsed during editing to perform a move (see `whileCollapsedForMove`).
    @ObservationIgnored private var isSuspendedForMove = false
    /// 屏幕外收纳失败时暂时缩窄隐藏分隔线，保留始终隐藏区的推离状态。
    @ObservationIgnored private var isUsingReachableDrawer = false
    /// Set by AppModel; used for navigation callbacks (Settings, Frost Bar).
    @ObservationIgnored weak var model: AppModel?

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let permissions: PermissionsService
    @ObservationIgnored private let scanner: MenuBarItemScanner
    /// How the menu bar is managed here (`MenuBarBackend`): the wide separators of macOS 26 or the bounded dividers
    /// of macOS 27 (`BoundedDivider`).
    @ObservationIgnored let backend: MenuBarBackend

    @ObservationIgnored private var iconItem: NSStatusItem?
    @ObservationIgnored private var hidden: SeparatorItem?
    @ObservationIgnored private var alwaysHidden: SeparatorItem?

    @ObservationIgnored private var rehideTask: Task<Void, Never>?
    /// Polls for "Rehide when you're done" while the icons are revealed (`startSmartRehide`).
    @ObservationIgnored private var smartRehideTask: Task<Void, Never>?
    /// What smart rehide was last waiting for (nil: not running); logged when the delay timer collapses instead.
    @ObservationIgnored private var smartRehideWaitingFor: String?
    /// Mouse monitors (global + local) that collapse immediately on an outside click while expanded inline.
    @ObservationIgnored private var outsideClickMonitors = EventMonitors()
    @ObservationIgnored private var commandMonitors = EventMonitors()
    @ObservationIgnored private var commandClick = CommandClick()
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    /// The display (active menu bar) the Frost icon's real window was last on.
    @ObservationIgnored private var iconDisplayID: CGDirectDisplayID?
    /// Multiple displays: clicks on a snowflake replica on another display that never reached the button
    /// (see `ReplicaClickDetector`).
    @ObservationIgnored private var replicaClicks = ReplicaClickDetector()
    @ObservationIgnored private var replicaClickMonitors = EventMonitors()
    @ObservationIgnored private var replicaClickTask: Task<Void, Never>?
    @ObservationIgnored private var screenParametersObserver: NSObjectProtocol?
    @ObservationIgnored private var displayRescanTask: Task<Void, Never>?
    /// The display setup last rescanned for: screen parameter notifications that don't change it (the Dock changing
    /// size) are ignored (`DisplayConfiguration`).
    @ObservationIgnored private var displayConfiguration: DisplayConfiguration?
    /// Environment variable `FROST_TEST_DROP_REPLICA_CLICKS=1` (VM testing only): drops replica clicks the system
    /// redelivers to the button, simulating a real Mac where the first click on a replica isn't delivered, to exercise
    /// the fallback path (the VM's virtual display redelivers, so it can't reproduce this otherwise).
    #if DEBUG
    private static let dropRedeliveredReplicaClicks =
        ProcessInfo.processInfo.environment["FROST_TEST_DROP_REPLICA_CLICKS"] == "1"
    #else
    private static let dropRedeliveredReplicaClicks = false
    #endif

    init(preferences: Preferences, permissions: PermissionsService, scanner: MenuBarItemScanner,
         backend: MenuBarBackend = .windowList) {
        self.preferences = preferences
        self.permissions = permissions
        self.scanner = scanner
        self.backend = backend
    }

    // MARK: - Installation

    /// The autosave names (and with them the identities) of Frost's control items.
    ///
    /// macOS 27 gets its own names: the 26 names are the keys of the saved *separator* positions, and reusing them
    /// would inherit a saved 5016 pt slot as a 27 divider's position. Items created under a fresh name land in the
    /// system's own slot and are placed by `OwnItemPlacer`.
    static let iconAutosaveName = FrostControlLocator.iconTitle
    static let hiddenAutosaveName = FrostControlLocator.hiddenSeparatorTitle
    static let alwaysHiddenAutosaveName = FrostControlLocator.alwaysHiddenSeparatorTitle
    static let accessibilityHiddenAutosaveName = "FoldBar27.HiddenDivider"
    static let accessibilityAlwaysHiddenAutosaveName = "FoldBar27.AlwaysHiddenDivider"

    var iconName: String { Self.iconAutosaveName }
    var hiddenName: String {
        backend == .accessibility ? Self.accessibilityHiddenAutosaveName : Self.hiddenAutosaveName
    }
    var alwaysHiddenName: String {
        backend == .accessibility ? Self.accessibilityAlwaysHiddenAutosaveName : Self.alwaysHiddenAutosaveName
    }

    /// 入口与分隔线分别注册。首次启用前保持菜单栏展开。
    func install() {
        guard iconItem == nil else { return }
        // Creation order decides the slot a fresh item lands in, and it is the opposite way round on the two
        // backends (measured; see `docs/macos-behavior.md`, "macOS 27"):
        // - 26: icon -> H -> AH, created earlier = further right, i.e. AH ends up left of H, left of the icon.
        // - 27: a new item takes the first free slot of the trailing area, and a later item goes to its right, so
        //   the same "AH, H, icon" order is created back to front: AH, then H, then the icon.
        // Never call removeStatusItem on quit: it deletes the saved position.
        if backend == .accessibility {
            alwaysHidden = SeparatorItem(autosaveName: alwaysHiddenName, backend: backend)
            hidden = SeparatorItem(autosaveName: hiddenName, backend: backend)
        }
        // AppKit 从右边缘计数。仅新装或入口已落入隐藏区时重定位，保留手动调整过的外部位置。
        if backend == .windowList {
            let defaults = UserDefaults.standard
            let key = "NSStatusItem Preferred Position \(Self.iconAutosaveName)"
            let divider = defaults.double(forKey: "NSStatusItem Preferred Position \(hiddenName)")
            if defaults.object(forKey: key) == nil || (divider > 0 && defaults.double(forKey: key) >= divider) {
                defaults.set(0.0, forKey: key)
            }
        }
        let icon = makeIcon()
        iconItem = icon
        if let window = icon.button?.window {
            // When the active menu bar moves to another display, the real window moves with it: rescan right away
            // (both the frames in `items` and their display changed).
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let screen = self.iconWindow?.screen else { return }
                    let id = screen.displayID ?? 0
                    // Also fires when the status item is created (no screen -> main display): only record real
                    // display changes.
                    defer { self.iconDisplayID = id }
                    guard let previous = self.iconDisplayID, previous != id else { return }
                    FrostLog.sections.notice(
                        "the Frost icon moved from display \(previous) to \(id) (active menu bar changed); rescanning")
                    // The bounded dividers are sized from the display they are on: moving the active menu bar to a
                    // smaller display would leave them above its half-display bound, where the system ignores the
                    // width and collapsing hides nothing.
                    self.updateDividerWidthsForDisplay()
                    self.scanner.scheduleRescan(after: .milliseconds(100))
                }
            }
        }

        updateReplicaClickMonitors()
        displayConfiguration = .current
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateReplicaClickMonitors()
                let current = DisplayConfiguration.current
                guard current != self.displayConfiguration else { return }
                self.displayConfiguration = current
                self.rescanAfterDisplayChange()
            }
        }

        if backend != .accessibility {
            let pushOut = preferences.enabled && permissions.canManageItems ? windowListPushOutLength : 0
            hidden = SeparatorItem(autosaveName: hiddenName, backend: backend, initialLength: pushOut)
            // Initial state is `.collapsed`: `hidden` pushes `alwaysHidden` off screen, so `alwaysHidden` starts
            // compact (16 pt) and never allocates a wide backing store unless `.expanded` is used.
            alwaysHidden = SeparatorItem(autosaveName: alwaysHiddenName, backend: backend, initialLength: 0)
        } else {
            resetDividerWidths()
        }
        applyLengths()
        settleAndRescan()
        observeBadges()
        observeCommandClicks()
        // macOS 27: items created under a fresh name land in the system's first free slot (on a busy bar: behind the
        // overflow chevron), so Frost puts them where they belong. Needs Accessibility, which is also what the
        // section model and the layout editor need; without it the user can ⌘-drag the dividers themselves.
    }

    // MARK: - Placing Frost's own items (macOS 27)

    @ObservationIgnored private var placementTask: Task<Void, Never>?

    /// 只在已启用且允许操作时安排本应用的分隔线。由授权、解锁和结束编辑触发。
    func schedulePlacement() {
        guard backend == .accessibility, preferences.enabled, scanner.isActive(), !isEditing,
              placementTask == nil, !hasPlacedOwnItems else { return }
        placementTask = Task { [weak self] in
            for attempt in 1...Self.placementAttempts {
                guard self?.scanner.isActive() == true, self?.isEditing == false else { break }
                let placed = await self?.placeOwnItems()
                guard let self else { return }
                // Placement only counts as done when the items really ended up where they belong (read back from
                // Accessibility). A failed attempt is usually transient — the user's mouse was down, another move was
                // running, the layout editor was open — so it is retried a couple of times instead of leaving the
                // snowflake in the slot a fresh item lands in (behind the overflow chevron on a busy bar).
                if placed == true {
                    self.hasPlacedOwnItems = true
                    break
                }
                if Task.isCancelled { break }
                FrostLog.sections.notice("placement attempt \(attempt, privacy: .public) did not take; trying again")
                try? await Task.sleep(for: Self.placementRetryDelay)
            }
            self?.placementTask = nil
        }
    }

    /// Whether Frost's own items have been placed this launch (`placeOwnItems`). Until then, keeping relaunched icons
    /// in their sections waits (`NewItemPlacer`): the placement itself checks them first, against the dividers where
    /// the previous run left them.
    @ObservationIgnored private(set) var hasPlacedOwnItems = false

    /// Frost's own items on macOS 27 (nil on 26), for reading which band the bar has an icon in
    /// (`ArrangedSectionKeeper`).
    var accessibilityDividers: ArrangedSectionKeeper.Dividers? {
        guard backend == .accessibility, let hiddenPair = hidden?.companionName,
              let alwaysHiddenPair = alwaysHidden?.companionName else { return nil }
        return ArrangedSectionKeeper.Dividers(alwaysHidden: ownID(alwaysHiddenName),
                                              alwaysHiddenPair: ownID(alwaysHiddenPair),
                                              hidden: ownID(hiddenName), hiddenPair: ownID(hiddenPair),
                                              icon: ownID(iconName))
    }

    /// 先定位入口，再将分隔线对齐用户指定的分组。
    private func placeOwnItems() async -> Bool {
        guard let model, iconItem != nil, !isEditing, scanner.isActive() else { return false }
        // A collapsed divider is a very wide window: its center is nowhere near the slot the user sees, and the
        // items it pushed out are only readable with stale frames. Place with everything narrow, restore afterwards.
        hidden?.mode = .zero
        alwaysHidden?.mode = .zero
        defer { applyLengths() }

        // Place the snowflake immediately left of the system items, then align the narrow divider pairs with
        // the user's sections. Each own-item drag still requires a positive Frost hit at its current centre.
        let iconPlaced = await placeOwnItem(named: iconName, followedBy: .left(of: .trailingSystemItem), in: model)
        let boundariesPlaced = await alignAccessibilityBoundaries()
        await scanner.refreshOwnership()
        return iconPlaced && boundariesPlaced
    }

    /// Places each bounded pair at the boundary of the user's arrangement, with everything narrow. Merely
    /// consuming space at the far left can overflow arbitrary icons without hiding the requested section.
    ///
    /// Icons the system re-added elsewhere (a relaunch) are first moved back into their arranged sections
    /// (`NewItemPlacer.restoreRelaunchedItemsWhileRevealed`), against the dividers where they still are, so the
    /// alignment below sees a bar that matches the arrangement. The anchors also ignore icons left of the Always Hidden
    /// pair (`ArrangedSectionKeeper.hiddenAlignmentAnchor`): an icon left out there (a new app's, or one whose restore
    /// failed) would otherwise drag the Hidden divider to the far left and reveal the whole Hidden section.
    @discardableResult
    func alignAccessibilityBoundaries() async -> Bool {
        guard backend == .accessibility, let model, !model.mover.isBusy,
              let hiddenName2 = hidden?.companionName, let alwaysHiddenName2 = alwaysHidden?.companionName
        else { return backend != .accessibility }
        return await revealingForMove {
            if !isEditing { await model.newItems.restoreRelaunchedItemsWhileRevealed() }
            await scanner.refreshOwnership()
            let own = ownItems()
            let iconX = own.first { $0.autosaveName == iconName }?.frame.minX ?? .greatestFiniteMagnitude
            let pairX = own.first { $0.autosaveName == alwaysHiddenName2 }?.frame.maxX ?? -.greatestFiniteMagnitude
            let visible = ArrangedSectionKeeper.hiddenAlignmentAnchor(in: model.layout, afterX: pairX, beforeX: iconX)
            let h = await placeOwnItem(named: hiddenName, followedBy: .item(visible?.windowID ?? ownID(iconName)), in: model)
            let hp = await placeOwnItem(named: hiddenName2, followedBy: .right(ofOwnItem: hiddenName), in: model)
            await scanner.refreshOwnership()
            let firstHidden = model.layout[.hidden, default: []].first?.windowID ?? ownID(hiddenName)
            let a = await placeOwnItem(named: alwaysHiddenName, followedBy: .item(firstHidden), in: model)
            let ap = await placeOwnItem(named: alwaysHiddenName2, followedBy: .right(ofOwnItem: alwaysHiddenName), in: model)
            return h && hp && a && ap
        }
    }

    /// What a placed item must end up next to.
    private indirect enum PlacementAnchor {
        case item(CGWindowID)
        /// Immediately left of the trailing system items (the clock, the Control Center button).
        case trailingSystemItem
        /// Immediately left of the leftmost item of another app: the left end of the trailing area.
        case leftmostItem
        /// Immediately right of one of Frost's own items.
        case right(ofOwnItem: String)

        /// Immediately left of the leftmost of `kind`.
        static func left(of kind: PlacementAnchor) -> PlacementAnchor { kind }
    }

    /// ⌘-drags one of Frost's own status items until it sits immediately left of its anchor. Status items snap to
    /// slots, and a ⌘-drag lands a little left of where the mouse-up was posted (the items on that side slide over
    /// while the item is lifted), so the requested x is corrected by what the previous attempt missed by — up to
    /// `placementAttempts` times. Runs inside `ItemMover.transaction`, like every other move.
    @discardableResult
    private func placeOwnItem(named name: String, followedBy anchor: PlacementAnchor, in model: AppModel) async -> Bool {
        placementCorrection = 0
        for attempt in 1...Self.placementAttempts {
            await scanner.refreshOwnership()
            guard scanner.isActive(), ownItems().contains(where: { $0.autosaveName == name }) else { return false }
            guard let target = placementTarget(of: anchor) else {
                FrostLog.sections.notice("not placing \(name, privacy: .public): its anchor is unknown")
                return false
            }
            if placementIsSatisfied(itemID: ownID(name), anchor: anchor) {
                FrostLog.sections.notice("\(name, privacy: .public) is already in place")
                return true
            }
            let request = target + placementCorrection
            guard let landed = await dragOwnItem(named: name, toX: request, in: model) else { return false }
            placementCorrection = target - landed
            FrostLog.sections.notice("""
                placing \(name, privacy: .public): asked for x \(Int(request), privacy: .public), landed at \
                \(Int(landed), privacy: .public) (attempt \(attempt, privacy: .public))
                """)
        }
        return placementIsSatisfied(itemID: ownID(name), anchor: anchor)
    }

    /// How far the last placement missed by; added to the next request (the drag's landing lags the request).
    @ObservationIgnored private var placementCorrection: CGFloat = 0

    static let placementAttempts = 3
    static let placementRetryDelay: Duration = .seconds(5)

    private func ownID(_ name: String) -> CGWindowID { AXMenuBarInventory.ownWindowID(autosaveName: name) }

    private func placementTargetID(of anchor: PlacementAnchor) -> CGWindowID? {
        switch anchor {
        case .item(let id): return id
        case .right(let name): return ownID(name)
        case .trailingSystemItem: return trailingSystemAnchor()?.windowID
        case .leftmostItem: return leftmostItem()?.windowID
        }
    }

    /// The x the item's center is dragged to.
    private func placementTarget(of anchor: PlacementAnchor) -> CGFloat? {
        switch anchor {
        case .item(let id): return scanner.items.first { $0.windowID == id }?.frame.minX
        case .right(let name): return ownItems().first { $0.autosaveName == name }?.frame.maxX
        case .trailingSystemItem: return trailingSystemAnchor()?.frame.minX
        case .leftmostItem: return leftmostItem()?.frame.minX
        }
    }

    /// Whether the item ended up against its anchor, on the side it belongs (`OwnItemPlacement`).
    private func placementIsSatisfied(itemID: CGWindowID, anchor: PlacementAnchor) -> Bool {
        guard let nextID = placementTargetID(of: anchor),
              let item = scanner.items.first(where: { $0.windowID == itemID }),
              let anchorItem = scanner.items.first(where: { $0.windowID == nextID })
        else { return false }
        let side: OwnItemPlacement.Side = switch anchor {
        case .right: .right
        case .trailingSystemItem, .leftmostItem, .item: .left
        }
        return OwnItemPlacement.isSatisfied(item: item.frame, anchor: anchorItem.frame, side: side)
    }

    /// The leftmost item of another app: the left end of the trailing area.
    private func leftmostItem() -> MenuBarItem? {
        let ownIDs = Set(ownItems().map { ownID($0.autosaveName) })
        return scanner.items.filter { !ownIDs.contains($0.windowID) && $0.frame.width > 0 }
            .min { $0.frame.minX < $1.frame.minX }
    }

    /// The item the snowflake belongs immediately left of (`SystemItemAnchor`).
    private func trailingSystemAnchor() -> MenuBarItem? {
        let ownIDs = Set(ownItems().map { ownID($0.autosaveName) })
        let display = scanner.menuBarDisplay?.frame ?? CGDisplayBounds(CGMainDisplayID())
        return SystemItemAnchor.trailingAnchor(among: scanner.items, own: ownIDs, displayBounds: display)
    }

    /// ⌘-drags one of Frost's own status items to `toX`; returns where it landed (nil when nothing was posted).
    private func dragOwnItem(named name: String, toX: CGFloat, in model: AppModel) async -> CGFloat? {
        guard !model.mover.isBusy,
              let item = ownItems().first(where: { $0.autosaveName == name }) else { return nil }
        let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
        // The mouse-down has to land on *this* item. Its window frame is what AppKit reports, and on a crowded bar the
        // item can be in the system's overflow, or still moving after the dividers shrank — posting at a stale centre
        // would press whatever is there, which may be another app's icon. So the system is asked which process owns
        // the element at that point, exactly as `ItemMover.moveDirect` does for a third-party item.
        switch await Task.detached(operation: { AXExtrasReader.processAt(center) }).value {
        case getpid():
            break
        case let other?:
            FrostLog.sections.notice("""
                not placing \(name, privacy: .public): the point (\(Int(center.x), privacy: .public),                 \(Int(center.y), privacy: .public)) belongs to process \(other, privacy: .public), not to Frost
                """)
            return nil
        case nil:
            FrostLog.sections.notice("""
                not placing \(name, privacy: .public): Accessibility does not report an element at                 (\(Int(center.x), privacy: .public), \(Int(center.y), privacy: .public))
                """)
            return nil
        }
        do {
            return try await model.mover.transaction {
                let result = await Task.detached {
                    OwnItemDrag.post(itemCenter: center, toX: toX)
                }.value
                guard let result, result.posted else {
                    FrostLog.sections.notice("placement of \(name, privacy: .public) not posted: the mouse is busy")
                    return nil
                }
                // The order settles over a few frames; read it back before judging where it landed.
                var landed: CGFloat?
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(150))
                    await scanner.refreshOwnership()
                    landed = ownItems().first { $0.autosaveName == name }?.frame.midX
                }
                return landed
            }
        } catch {
            FrostLog.sections.error("placing \(name, privacy: .public) failed: \(error, privacy: .public)")
            return nil
        }
    }

    /// Frost's own status items with their current frames (`AXMenuBarInventory.OwnItem`), for the scanner's
    /// Accessibility source: on 27 no window list can tell Frost where its own icon and dividers are.
    func ownItems() -> [AXMenuBarInventory.OwnItem] {
        var result: [AXMenuBarInventory.OwnItem] = []
        if let frame = iconItem?.button?.window.map({ ScreenCoordinates.cgRect(fromAppKit: $0.frame) }) {
            result.append(AXMenuBarInventory.OwnItem(autosaveName: iconName, frame: frame))
        }
        if let frame = hidden?.cgFrame { result.append(.init(autosaveName: hiddenName, frame: frame)) }
        if let frame = alwaysHidden?.cgFrame { result.append(.init(autosaveName: alwaysHiddenName, frame: frame)) }
        for divider in [hidden, alwaysHidden].compactMap({ $0 }) {
            if let name = divider.companionName, let frame = divider.companion?.cgFrame {
                result.append(.init(autosaveName: name, frame: frame))
            }
        }
        return result
    }

    /// 在尚未适配的系统上仅提供设置和退出入口。
    func installNoticeOnly() {
        isManagingMenuBar = false
        iconItem = makeIcon()
    }

    /// Whether Frost manages the menu bar (separators, sections, the Frost Bar); false on an unsupported macOS
    /// (`installNoticeOnly`).
    @ObservationIgnored private(set) var isManagingMenuBar = true

    /// The snowflake status item, with its own image view and the drawer badge.
    private func makeIcon() -> NSStatusItem {
        let icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        icon.autosaveName = Self.iconAutosaveName
        icon.isVisible = true
        if let button = icon.button {
            button.target = self
            button.action = #selector(iconClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            // NSButton doesn't expose its internal image view; add our own to control symbol size and centering.
            let imageView = NSImageView()
            imageView.image = NSImage(systemSymbolName: "tray.full", accessibilityDescription: nil)
            // The status bar button configures a `button.image` symbol to the menu bar glyph size, but not our own
            // image view: unconfigured, the snowflake looks noticeably smaller and thinner than neighboring Wi-Fi or
            // third-party icons. (SF Symbols are template images and follow the menu bar's appearance.)
            imageView.symbolConfiguration = Self.iconSymbolConfiguration
            imageView.imageScaling = .scaleNone
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.setAccessibilityElement(false)
            button.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            ])
            let badge = NSView()
            badge.wantsLayer = true
            badge.layer?.cornerRadius = Self.updateBadgeSize / 2
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.isHidden = true
            badge.setAccessibilityElement(false)
            button.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.widthAnchor.constraint(equalToConstant: Self.updateBadgeSize),
                badge.heightAnchor.constraint(equalToConstant: Self.updateBadgeSize),
                badge.centerXAnchor.constraint(equalTo: imageView.trailingAnchor),
                badge.centerYAnchor.constraint(equalTo: imageView.topAnchor, constant: 1),
            ])
            updateBadge = badge
        }
        return icon
    }

    // MARK: - 抽屉消息

    @ObservationIgnored private var updateBadge: NSView?
    static let iconSymbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
    static let updateBadgeSize: CGFloat = 7
    private let badges = BadgeMonitor()

    /// 用一份快照同时驱动菜单栏提示与抽屉上的角标。
    private func observeBadges() {
        badges.onChange = { [weak self] summary in
            guard let self else { return }
            updateBadge?.layer?.backgroundColor = NSColor.systemRed.cgColor
            updateBadge?.isHidden = summary == nil
            refreshIconLabel()
        }
        observeBadgeInputs()
    }

    /// 只改辅助功能文案，保留分隔线的系统标识和保存位置。
    func refreshLabels() {
        refreshIconLabel()
        let label = preferences.language.text("折栏分隔线", "FoldBar Divider")
        for separator in [hidden, alwaysHidden].compactMap({ $0 }) {
            separator.item.button?.setAccessibilityLabel(label)
            separator.companion?.item.button?.setAccessibilityLabel(label)
        }
    }

    private func refreshIconLabel() {
        let language = preferences.language
        iconItem?.button?.setAccessibilityLabel(language.label(language.appName, badge: badges.values.isEmpty ? nil : .dot))
    }

    var drawerOpen = false
    var badgeValues: [CGWindowID: AppBadge] { badges.values }

    private func observeBadgeInputs() {
        let (items, mode, expanded) = withObservationTracking {
            let active = permissions.canManageItems && preferences.enabled && model?.presence.isAway == false
            let items = active && preferences.badgeMode != .off
                ? (model?.editor.quickMove?.drawerItems ?? model?.drawerItems ?? []) : []
            return (items, preferences.badgeMode, drawerOpen)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeBadgeInputs() }
        }
        badges.update(items: items, mode: mode, expanded: expanded)
    }

    // MARK: - Control item windows

    /// Window IDs of Frost's three control items in the scan results (`button.window.windowNumber` is not a CG window ID).
    /// Matched by button window frame (converted to CG coordinates), falling back to the window title; returns a
    /// value only if all three are found.
    var controlWindows: FrostControlWindows? {
        // macOS 27: Frost's own items are identified by the names they were created with. The locator below matches
        // by frame or by title, and on 27 neither is dependable for them — a divider held as a thin line reports an
        // Accessibility frame that differs from its window's, and the 26 titles are not the ones in use — so the
        // three IDs are derived from the names directly instead.
        if backend == .accessibility {
            guard ownItemNames != nil else { return nil }
            return FrostControlWindows(icon: ownID(iconName), hiddenSeparator: ownID(hiddenName),
                                       alwaysHiddenSeparator: ownID(alwaysHiddenName))
        }
        return scanner.windowControls
    }

    /// CG frames of the real windows of Frost's three control items (the scanner uses them to find the display with the
    /// active menu bar and to tell replicas on other displays apart).
    var controlFrames: FrostControlFrames? {
        guard iconItem != nil else { return nil }
        return FrostControlFrames(icon: iconItem?.button?.window.map { ScreenCoordinates.cgRect(fromAppKit: $0.frame) },
                                  hidden: hidden?.cgFrame, alwaysHidden: alwaysHidden?.cgFrame)
    }

    /// The status bar window holding the Frost icon button (the Frost Bar positions itself by it and checks whether a
    /// click landed on the icon).
    ///
    /// Multiple displays: this is the **real** window, always on the display with the active menu bar (it moves to
    /// whichever display's menu bar the user clicks or focuses; other displays show replicas, see
    /// `MenuBarDisplayResolver`). Clicking the snowflake on a secondary display first moves the real window there, then
    /// (in a VM) redelivers the click to it, so the Frost Bar opens under the clicked snowflake. On a real Mac the click
    /// may not reach the button (first click does nothing); `ReplicaClickDetector` detects and replays it
    /// (`replicaClickMonitors`).
    var iconWindow: NSWindow? { iconItem?.button?.window }

    // MARK: - State

    /// 处于编辑状态时只保存意图，结束编辑再应用分隔宽度。
    func setState(_ newState: State) {
        state = newState
        guard !isEditing else { return }
        applyLengths()
        settleAndRescan()
        if newState == .collapsed { cancelAutoRehide() } else { armAutoRehide() }
    }

    func beginEditing() {
        cancelAutoRehide()
        isEditing = true
        state = .collapsed
        applyLengths()
        settleAndRescan()
    }

    /// Ends editing and collapses. If a move transaction is in progress, the caller (LayoutEditorModel) should await it first.
    func endEditing() {
        model?.rememberAccessibilityOrder()
        isEditing = false
        setState(.collapsed)
        schedulePlacement()
    }

    /// 点击、快捷键及默认收纳共用。先尝试原有屏幕外落点，失败后让分隔线短暂可见。
    /// 必须在 ItemMover 的独占事务内调用，恢复分隔宽度后才确认与保存分组。
    func moveIntoDrawer(_ item: MenuBarItem, using mover: ItemMover) async throws -> MenuBarSection {
        let retryable: [ItemMoveError] = [.didNotMove, .immovable, .itemNotFound, .targetNotFound]
        do {
            return try await mover.moveIntoDrawer(item)
        } catch let error as ItemMoveError where retryable.contains(error) {
            // 失败的拖动仍可能已经落位。屏幕外无法确定归属时，等分隔线缩窄后再重新识别。
            do {
                if let section = try await mover.confirmedDrawerSection(of: item) { return section }
            } catch ItemMoveError.immovable {
                // 临时显示原件后 resolveMovableItem 必须确认唯一身份，否则仍然禁止拖动。
            }
            guard backend == .windowList, state == .collapsed, preferences.enabled,
                  permissions.canManageItems, !mover.isShuttingDown else { throw error }
            FrostLog.layout.notice("screen-external drawer drop failed; using a visible divider for item \(item.id)")
        }

        let baseline = statusFrames()
        isUsingReachableDrawer = true
        applyLengths()
        await waitForSettle(baseline: baseline)
        let result: Result<Void, Error>
        do {
            let current = try await mover.resolveMovableItem(item)
            guard let controls = controlWindows else { throw ItemMoveError.frostIconUnavailable }
            try await mover.move(current.id, to: .leftOf(controls.hiddenSeparator), until: .beforeHiddenSeparator)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        // 无论成功、失败或取消，都先复位分隔线，避免用户的菜单栏停留在临时展开状态。
        let restoreBaseline = statusFrames()
        isUsingReachableDrawer = false
        applyLengths()
        await waitForSettle(baseline: restoreBaseline)
        scanner.rescan()
        // 控件错位、取消等错误必须上报，不能被一次暂时的位置判断覆盖。
        if case .failure(let error) = result {
            guard let moveError = error as? ItemMoveError, retryable.contains(moveError) else { throw error }
        }
        if let section = try await mover.confirmedDrawerSection(of: item) { return section }
        throw ItemMoveError.didNotMove
    }

    /// Runs `body` with the menu bar temporarily collapsed (separators pushed out) during editing, then restores the
    /// editing state; both switches wait for frames to settle and rescan.
    ///
    /// On a crowded notched display, items that don't fit in editing state are tucked under the notch, so their x doesn't
    /// reflect the real order and moves can't be verified (on a real Mac they also fail silently). Collapsed, everything
    /// to the left is pushed off screen together, the order is reliable, and moves routed by window ID complete and
    /// verify normally. Outside editing, runs `body` directly.
    func whileCollapsedForMove<T>(_ body: () async throws -> T) async rethrows -> T {
        guard isEditing, !isSuspendedForMove, !(backend == .windowList && preferences.enabled) else { return try await body() }
        isSuspendedForMove = true
        applyLengths()
        await waitForSettle()
        scanner.rescan()
        do {
            let result = try await body()
            await resumeEditingAfterMove()
            return result
        } catch {
            await resumeEditingAfterMove()
            throw error
        }
    }

    private func resumeEditingAfterMove() async {
        isSuspendedForMove = false
        applyLengths()
        await waitForSettle()
        scanner.rescan()
    }

    /// Runs `body` with every item drawn (both dividers take no width) and restores the section state afterwards;
    /// the macOS 27 counterpart of `whileCollapsedForMove`.
    ///
    /// A move on 27 starts on the item itself, and a hidden item keeps reporting the frame it had before it left the
    /// bar, so the drag would start in the wrong place. Everything is drawn for the duration of the move, which also
    /// makes the neighbours the destination is computed against the ones the user sees. No-op on 26, where the
    /// window list is reliable with the sections collapsed.
    func revealingForMove<T>(_ body: () async throws -> T) async rethrows -> T {
        guard backend == .accessibility, !isRevealedForMove else { return try await body() }
        isRevealedForMove = true
        await applyAccessibilityLengthsAndWait()
        scanner.rescan()
        do {
            let result = try await body()
            await endRevealForMove()
            return result
        } catch {
            await endRevealForMove()
            throw error
        }
    }

    /// Puts the dividers back to the section state after a move that needed everything drawn.
    private func endRevealForMove() async {
        model?.rememberAccessibilityOrder()
        isRevealedForMove = false
        await applyAccessibilityLengthsAndWait()
        scanner.rescan()
    }

    /// Observe the actual length change from its pre-change frames, without the general settle wait's minimum
    /// delay. Already-narrow editing/placement needs no geometry wait. This is pacing only: callers still have
    /// to reacquire and hit-test the exact item before input, and observe the resulting order after a move.
    private func applyAccessibilityLengthsAndWait() async {
        let baseline = statusFrames()
        let lengths = [hidden?.item.length, alwaysHidden?.item.length]
        applyLengths()
        guard lengths != [hidden?.item.length, alwaysHidden?.item.length] else { return }
        _ = await waitForFastSettle(baseline: baseline, timeout: .milliseconds(500))
    }

    /// Whether the dividers are currently held narrow for a move (`revealingForMove`).
    @ObservationIgnored private var isRevealedForMove = false
    var usesLiveAccessibilityOrder: Bool { isEditing || isRevealedForMove || state == .expandedAll }

    private func applyLengths() {
        guard let hidden, let alwaysHidden else { return }
        // 尚未授权时保留 AppKit 原生宽度，避免两个 1 pt 窗口在首次授权时匹配同一个 ID。
        if backend == .windowList && !permissions.canManageItems {
            hidden.mode = .compact
            alwaysHidden.mode = .compact
            return
        }
        if isRevealedForMove || !permissions.canManageItems || (!preferences.enabled && !isEditing) {
            hidden.mode = .zero
            alwaysHidden.mode = .zero
            return
        }
        if backend == .windowList {
            let pushOut = windowListPushOutLength
            hidden.collapseWidth = pushOut
            alwaysHidden.collapseWidth = pushOut
        } else {
            hidden.collapseWidth = model?.layout[.hidden, default: []].isEmpty == false ? hiddenCollapseWidth : 0
            alwaysHidden.collapseWidth = model?.layout[.alwaysHidden, default: []].isEmpty == false ? alwaysHiddenCollapseWidth : 0
        }
        if backend == .windowList && isUsingReachableDrawer {
            alwaysHidden.mode = .pushOut
            // 用可见的细线确保系统生成可命中的分隔窗口。
            hidden.mode = .line
            return
        }
        // 26 可直接读到屏幕外的原窗口。启用后编辑也保持收起，不再把抽屉图标全部放回顶部。
        if isEditing && backend == .windowList && preferences.enabled {
            applySectionLengths()
            return
        }
        if isEditing && isSuspendedForMove {
            hidden.mode = .pushOut
            alwaysHidden.mode = backend == .windowList ? .compact : .pushOut
            return
        }
        if isEditing {
            // 首次设置和 macOS 27 编辑时展开两条分隔线。
            // On 27 an item the bar isn't drawing keeps reporting the frame it had
            // before it left, so the editor's sections and the neighbours a drop is resolved against are only true
            // while everything is drawn.
            hidden.mode = .line
            alwaysHidden.mode = .line
            return
        }
        applySectionLengths()
    }

    /// 旧版把入口拖到分隔线左侧、或系统按位置误拖入口时，直接缩回分隔线，保留入口供用户操作。
    func revealDisplacedEntry() -> Bool {
        guard backend == .windowList, let hidden, let alwaysHidden,
              let icon = controlFrames?.icon, let divider = hidden.cgFrame,
              icon.minY == divider.minY, icon.midX < divider.midX else { return false }
        hidden.mode = .zero
        alwaysHidden.mode = .zero
        return true
    }

    private func applySectionLengths() {
        guard let hidden, let alwaysHidden else { return }
        switch state {
        case .collapsed:
            if revealDisplacedEntry() { return }
            hidden.mode = .pushOut
            // On macOS 26, `hidden` already pushes `alwaysHidden` and all Always Hidden items off screen; keeping
            // `alwaysHidden` compact (16 pt, un-narrowed so off-screen drop points and replica widths stay intact)
            // avoids a second wide `NSStatusBarWindow` backing store.
            alwaysHidden.mode = backend == .windowList ? .compact : .pushOut
        case .expandedAll:
            hidden.mode = .zero
            alwaysHidden.mode = .zero
        }
    }

    /// Push-out length on macOS 26: wide enough to clear the widest connected display (`PushOutSeparator`).
    private var windowListPushOutLength: CGFloat {
        PushOutSeparator.collapseWidth(displayWidths: NSScreen.screens.map(\.frame.width))
    }

    // MARK: - How much of the bar the dividers take (macOS 27)

    /// Width of the Hidden divider when its section is collapsed: how many icons leave the bar (see
    /// `BoundedDivider`: wider means fewer icons drawn, never "this exact icon is hidden").
    @ObservationIgnored private var hiddenCollapseWidth: CGFloat = 0
    /// The same for the Always Hidden divider.
    @ObservationIgnored private var alwaysHiddenCollapseWidth: CGFloat = 0

    /// Sizes the dividers from the current display setup: bounded widths on macOS 27 (`BoundedDivider.collapseWidth`)
    /// and widest-display push-out length on macOS 26 (`PushOutSeparator.collapseWidth`).
    private func updateDividerWidthsForDisplay() {
        guard hidden != nil else { return }
        if backend == .accessibility {
            resetDividerWidths()
        }
        applyLengths()
    }

    /// The names of Frost's own status items, including both companion dividers on macOS 27.
    private var ownItemNames: [String]? {
        let names = ownItems().map(\.autosaveName)
        return names.count == (backend == .accessibility ? 5 : 3) ? names : nil
    }

    static func clampDividerWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, BoundedDivider.minimumUsefulWidth), BoundedDivider.absoluteCap)
    }

    /// The starting widths of the bounded dividers on 27, from the display they are on.
    private func resetDividerWidths() {
        let width = BoundedDivider.collapseWidth(displayWidth: menuBarWidth) ?? BoundedDivider.minimumUsefulWidth
        hiddenCollapseWidth = width
        alwaysHiddenCollapseWidth = width
    }

    // MARK: - Waiting to settle

    /// Polls the CG frames of Frost's control item windows every 50 ms until two polls match (min 100 ms, timeout 500 ms).
    /// Measured: a length change applies after 55-61 ms and settles after 108-118 ms. To avoid declaring it settled
    /// before the change applies, the snapshot must also differ from the pre-change baseline before 250 ms. Only Frost's
    /// own windows are checked: other apps' icons may keep changing (width follows content), so "two matching polls"
    /// might never happen; items pushed around update in the same layout pass as the separators.
    func waitForSettle(baseline: [CGWindowID: CGRect]? = nil) async {
        let clock = ContinuousClock()
        let start = clock.now
        let baseline = baseline ?? statusFrames()
        var previous: [CGWindowID: CGRect]?
        while clock.now - start < .milliseconds(500) {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            let current = statusFrames()
            let elapsed = clock.now - start
            if elapsed >= .milliseconds(100), current == previous,
               current != baseline || elapsed >= .milliseconds(250) {
                return
            }
            previous = current
        }
    }

    /// Fast settle detection: polls the control item frames about every 16 ms and returns true once the change has
    /// applied (differs from `baseline`) and two polls match (`SettleDetector`), with no minimum wait; returns false if
    /// not confirmed within `timeout`. Frames are also checked around captures (`ItemImageCapturer` recaptures items
    /// that are still moving).
    func waitForFastSettle(baseline: [CGWindowID: CGRect], timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var detector = SettleDetector(baseline: baseline)
        while clock.now < deadline {
            do { try await Task.sleep(for: Self.fastSettlePoll) } catch { return false }
            if detector.observe(statusFrames()) { return true }
        }
        FrostLog.sections.error("the menu bar did not settle within \(timeout, privacy: .public) after changing sections")
        return false
    }

    static let fastSettlePoll: Duration = .milliseconds(16)

    /// Width of the menu bar Frost manages, for the bounded divider widths of macOS 27.
    private var menuBarWidth: CGFloat {
        if let width = iconItem?.button?.window?.screen?.frame.width, width > 0 { return width }
        if let width = scanner.menuBarDisplay?.frame.width, width > 0 { return width }
        return CGDisplayBounds(CGMainDisplayID()).width
    }

    /// CG frames of Frost's control item windows; before the controls are located, all status windows on the scanned
    /// menu bar row (the display with the active menu bar).
    ///
    /// On 27 only Frost's own items exist as windows at all, and their frames are read from AppKit directly, so
    /// waiting for the bar to settle needs no window list and no Accessibility.
    private func statusFrames() -> [CGWindowID: CGRect] {
        if backend == .accessibility {
            return Dictionary(uniqueKeysWithValues: ownItems().map {
                (AXMenuBarInventory.ownWindowID(autosaveName: $0.autosaveName), $0.frame)
            })
        }
        let windows: [RawStatusWindow]
        if let ids = scanner.windowControls?.all {
            windows = StatusWindowParser.windows(withIDs: ids)
        } else {
            let row = scanner.menuBarDisplay?.frame ?? CGDisplayBounds(CGMainDisplayID())
            windows = StatusWindowParser.currentWindows().filter { abs($0.frame.minY - row.minY) < 1 }
        }
        return Dictionary(windows.map { ($0.windowID, $0.frame) }, uniquingKeysWith: { a, _ in a })
    }

    /// After a state change, waits to settle and then rescans so `scanner.items` (and `AppModel.layout`) reflect the
    /// new positions.
    private func settleAndRescan() {
        let baseline = statusFrames()
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            await self?.waitForSettle(baseline: baseline)
            guard !Task.isCancelled, let self else { return }
            self.scanner.rescan()
        }
    }

    // MARK: - Auto-rehide

    private func armAutoRehide() {
        cancelAutoRehide()
        guard !isEditing else { return }
        let delay = preferences.autoRehideDelay
        rehideTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            // Don't collapse while a menu is open (e.g. the user is in the menu of a just-revealed icon) or the
            // mouse is in the menu bar: check again later.
            while self?.shouldDeferAutoRehide == true {
                do { try await Task.sleep(for: Self.autoRehideRecheck) } catch { return }
            }
            guard let self, !self.isEditing, self.state != .collapsed else { return }
            if let waiting = self.smartRehideWaitingFor {
                // Smart rehide didn't fire before the delay: say why, so a report of icons staying shown too long can
                // be told apart from a missed presentation.
                FrostLog.sections.notice("""
                    rehiding after the delay; smart rehide was waiting for \(waiting, privacy: .public)
                    """)
            }
            self.setState(.collapsed)
        }
        startSmartRehide()
        outsideClickMonitors.add(
            matching: .leftMouseDown,
            // Clicks in other apps.
            global: { [weak self] event in
                guard !SyntheticEvents.isPostedByFrost(event) else { return }
                self?.outsideClick(at: NSEvent.mouseLocation)
            },
            // Clicks in Frost's own windows (Settings, onboarding). Frost's status items (snowflake, separators) are in
            // the menu bar and excluded by `outsideClick`; clicking the snowflake toggles via `handleIconClick`.
            local: { [weak self] event in
                guard !SyntheticEvents.isPostedByFrost(event) else { return }
                let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
                self?.outsideClick(at: point, in: event.window)
            })
    }

    /// A click outside the menu bar (AppKit global coordinates): collapse. `window` is the Frost window of a local
    /// event (status item windows don't count as outside). A click inside a popover hanging from the menu bar (one the
    /// user opened from a revealed icon, `MenuBarPresentation`) is the user working in it, not a click elsewhere:
    /// collapsing would move its icon away from under it.
    private func outsideClick(at point: NSPoint, in window: NSWindow? = nil) {
        guard !isEditing, state != .collapsed, !isInMenuBar(point) else { return }
        if let window, window.className.contains("StatusBar") { return }
        if window == nil, MenuBarPresentation.presentationContains(
            ScreenCoordinates.cgPoint(fromAppKit: point), windows: MenuBarPresentation.currentWindows(),
            menuBars: menuBarRects(), ownPID: getpid()) {
            FrostLog.sections.debug("click inside a popover opened from the menu bar; not rehiding")
            return
        }
        setState(.collapsed)
    }

    /// "Rehide when you're done" (`SmartRehide`): polls while the icons are revealed and collapses shortly (about
    /// 2 s) after a menu or popover the user opened from the menu bar closed, or they switched apps. The delay timer stays as the
    /// fallback. Ended by `cancelAutoRehide` (every state change, editing, a temporary expansion).
    private func startSmartRehide() {
        let start = SmartRehide(start: .now, frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let initialWindows = Set(MenuBarPresentation.currentWindows().map(\.windowID))
        smartRehideTask = Task { [weak self] in
            var policy = start
            var baseline = initialWindows
            while true {
                do { try await Task.sleep(for: Self.smartRehidePoll) } catch { return }
                guard let self, !self.isEditing, self.state != .collapsed else { return }
                let windows = MenuBarPresentation.currentWindows()
                // Quiet for a while: whatever appeared meanwhile (a notification banner) isn't something the user
                // opened from the menu bar. Taken before the check, so such a window never counts as a presentation.
                if policy.acceptsNewBaseline { baseline = Set(windows.map(\.windowID)) }
                let open = MenuBarPresentation.openWindows(in: windows, baseline: baseline,
                                                           menuBars: self.menuBarRects(), ownPID: getpid())
                let sample = SmartRehide.Sample(
                    time: .now, isPointerInMenuBar: self.isInMenuBar(NSEvent.mouseLocation),
                    isPresentationOpen: !open.isEmpty,
                    frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    isMouseButtonHeld: UserMouseButtons.isAnyHeld)
                self.smartRehideWaitingFor = Self.smartRehideWait(open: open, sample: sample)
                if case .collapse(let reason) = policy.update(sample) {
                    FrostLog.sections.notice("rehiding: \(reason.rawValue, privacy: .public)")
                    self.setState(.collapsed)
                    return
                }
            }
        }
    }

    private static let smartRehidePoll: Duration = .milliseconds(250)

    /// What keeps smart rehide from collapsing at `sample`, for the log: the open presentations (with their apps'
    /// bundle IDs), the pointer, a held button, or no trigger yet.
    private static func smartRehideWait(open: [MenuBarPresentation.Window], sample: SmartRehide.Sample) -> String {
        if !open.isEmpty {
            let windows = open.prefix(4).map { window in
                let app = window.ownerPID.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                return MenuBarPresentation.describe(window) + " of " + (app ?? "?")
            }
            return "an open menu or popover: " + windows.joined(separator: "; ")
        }
        if sample.isPointerInMenuBar { return "the pointer to leave the menu bar" }
        if sample.isMouseButtonHeld { return "a mouse button to be released" }
        return "a trigger (no menu or popover closed and no app switch since the icons were revealed)"
    }

    /// The menu bar of every display, in CG coordinates.
    private func menuBarRects() -> [CGRect] {
        NSScreen.screens.map { screen in
            let frame = ScreenCoordinates.cgRect(fromAppKit: screen.frame)
            return CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: menuBarHeight(of: screen))
        }
    }

    private static let autoRehideRecheck: Duration = .seconds(2)

    private var shouldDeferAutoRehide: Bool {
        ItemClicker.isMenuOnScreen() || isInMenuBar(NSEvent.mouseLocation)
    }

    private func cancelAutoRehide() {
        rehideTask?.cancel()
        rehideTask = nil
        smartRehideTask?.cancel()
        smartRehideTask = nil
        smartRehideWaitingFor = nil
        outsideClickMonitors.removeAll()
    }

    /// Whether a point (AppKit global coordinates) is inside the menu bar of its screen. The menu bar height is computed
    /// from the screen (`frame.maxY - visibleFrame.maxY`; 39 on notched displays), not `NSStatusBar.system.thickness`
    /// (which returns 22).
    private func isInMenuBar(_ point: NSPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })
        else { return false }
        return point.y >= screen.frame.maxY - menuBarHeight(of: screen)
    }

    private func menuBarHeight(of screen: NSScreen) -> CGFloat {
        PanelPlacement.menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
                                     fallback: iconItem?.button?.window?.frame.height ?? 24)
    }

    // MARK: - 菜单栏快捷收纳

    /// 指针离开顶部进入抽屉时，全屏应用可能已经收起菜单栏。仅在用户主动移出图标时
    /// 悬停入口上缘，看到真实入口后再换组。用户接管指针时不强行拉回。
    func withVisibleMenuBar(_ body: () async -> Void) async -> Bool {
        guard backend == .windowList, let controls = controlWindows,
              let icon = scanner.items.first(where: { $0.id == controls.icon }), !icon.isOnScreen else {
            await body()
            return true
        }
        guard let display = scanner.menuBarDisplay, let origin = CGEvent(source: nil)?.location,
              !UserMouseButtons.isAnyHeld else { return false }
        let edge = CGPoint(x: icon.frame.midX, y: display.frame.minY)
        guard display.frame.contains(edge),
              let hover = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                                  mouseCursorPosition: edge, mouseButton: .left) else { return false }
        let cursor = CursorConcealment.begin()
        defer { cursor.end(warpingTo: CGEvent(source: nil)?.location == edge ? origin : nil) }
        hover.post(tap: .cghidEventTap)
        let deadline = ContinuousClock.now + .milliseconds(750)
        while ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
            guard scanner.isActive(), !UserMouseButtons.isAnyHeld else { return false }
            if StatusWindowParser.windows(withIDs: [icon.id]).first?.isOnScreen == true {
                scanner.rescan()
                await body()
                return true
            }
        }
        return false
    }

    /// 只在启用收纳、已授权且用户在场时观察鼠标。系统继续处理原始事件和拖动。
    private func observeCommandClicks() {
        let active = withObservationTracking {
            preferences.enabled && permissions.canManageItems && model?.presence.isAway == false
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeCommandClicks() }
        }
        commandMonitors.removeAll()
        commandClick = CommandClick()
        guard active else { return }
        commandMonitors.add(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
                            global: { [weak self] event in self?.commandMouseEvent(event) },
                            local: { _ in })
    }

    var isTrackingCommandClick: Bool { commandClick.isTracking }

    /// 顶部快捷收纳和抽屉外部点击共用命中规则，系统项与折栏入口不会被当作收纳目标。
    func commandClickTarget(_ event: NSEvent, refresh: Bool = false) -> MenuBarItem? {
        guard event.type == .leftMouseDown, CommandClick.matches(event.modifierFlags), event.clickCount == 1,
              state == .collapsed, isInMenuBar(event.screenLocation), !SyntheticEvents.isPostedByFrost(event),
              let model, scanner.isActive(), !model.mover.isBusy, !model.editor.isQuickMoving else { return nil }
        if refresh { scanner.rescan() }
        let point = ScreenCoordinates.cgPoint(fromAppKit: event.screenLocation)
        guard let item = model.layout[.visible]?.first(where: { $0.isOnScreen && $0.frame.contains(point) }),
              model.editor.canMove(item) else { return nil }
        return item
    }

    /// 只接受按下、松开都落在同一可见原件上的点击。过滤折栏自己发出的 ⌘ 拖动。
    private func commandMouseEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            commandClick = CommandClick()
            guard let item = commandClickTarget(event, refresh: true) else { return }
            commandClick.begin(item, at: ScreenCoordinates.cgPoint(fromAppKit: event.screenLocation))
            return
        }
        guard commandClick.isTracking else { return }
        let point = ScreenCoordinates.cgPoint(fromAppKit: event.screenLocation)
        if event.type == .leftMouseDragged {
            commandClick.track(point)
            return
        }
        guard let item = commandClick.finish(at: point), CommandClick.matches(event.modifierFlags),
              !SyntheticEvents.isPostedByFrost(event), let model else { return }
        Task {
            scanner.rescan()
            guard model.layout[.visible]?.contains(where: {
                $0.id == item.id && $0.pid == item.pid && $0.identity == item.identity &&
                $0.isOnScreen && $0.frame.contains(point)
            }) == true else { return }
            await model.editor.commandMove(item, intoDrawer: true)
        }
    }

    // MARK: - Frost icon

    @objc private func iconClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            // 辅助功能的 AXPress 没有鼠标事件，按普通点击处理。
            if isManagingMenuBar { handleIconClick(context: false, option: false, screen: sender.window?.screen) }
            else { showMenu() }
            return
        }
        // Unsupported macOS: every click shows the menu with the notice; nothing toggles.
        guard isManagingMenuBar else {
            showMenu()
            return
        }
        if Self.dropRedeliveredReplicaClicks, replicaClicks.hasPendingClick {
            FrostLog.sections.notice("test: dropping the redelivered click on the replica (FROST_TEST_DROP_REPLICA_CLICKS)")
            return
        }
        guard replicaClicks.actionReceived(eventTime: event.timestamp) else {
            // This click was already replayed by `fireReplicaClickIfDue` (the system delivered it to the button late):
            // don't toggle again.
            FrostLog.sections.notice("ignoring a late Frost icon action for a replica click that was already handled")
            return
        }
        // MenuBarAgent can redeliver a 27 status-item action without the held modifier flags. Preserve the
        // event's flags and include the currently held keys on that backend; the 26 event path is unchanged.
        let flags = backend == .accessibility ? event.modifierFlags.union(NSEvent.modifierFlags) : event.modifierFlags
        let isContextClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && flags.contains(.control))
        FrostLog.sections.debug("Frost icon action (event type \(event.type.rawValue, privacy: .public))")
        handleIconClick(context: isContextClick, option: flags.contains(.option),
                        screen: clickedScreen(for: event))
    }

    /// The display a click on the Frost icon happened on. After a click on another display's replica, the system can
    /// deliver the click to the button before it moves the real window to that display (seen in the VM during a
    /// Frost Bar live refresh round), so the window's screen may still be the previous one; the pointer is where the
    /// user clicked. Non-mouse actions (e.g. VoiceOver) use the window's screen.
    private func clickedScreen(for event: NSEvent) -> NSScreen? {
        let windowScreen = iconItem?.button?.window?.screen
        guard [.leftMouseUp, .rightMouseUp, .leftMouseDown, .rightMouseDown].contains(event.type) else {
            return windowScreen
        }
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? windowScreen
    }

    /// 点击展开抽屉，按住 Option 临时显示全部，右键进入管理菜单。
    private func handleIconClick(context: Bool, option: Bool, screen: NSScreen?) {
        model?.presence.userClickedFrostIcon()
        if context {
            showMenu()
            return
        }
        if isEditing && drawerOpen {
            model?.closeDrawer()
            return
        }
        if isEditing {
            handleIconClickWhileEditing(option: option, screen: screen)
            return
        }
        // The mode depends on Accessibility: read it now, a grant made in System Settings while Frost wasn't active
        // may not have reached the cached value yet.
        permissions.refresh()
        guard permissions.canManageItems, preferences.enabled else {
            model?.openSettings()
            return
        }
        if option || state != .collapsed {
            toggleReveal()
        } else {
            model?.toggleFrostBar()
        }
    }

    @objc private func toggleReveal() {
        guard !isEditing, model?.mover.isBusy != true else { return }
        model?.closeDrawer()
        setState(state == .collapsed ? .expandedAll : .collapsed)
    }

    /// 启用后点击入口即可结束编辑并打开抽屉。首次配置和移动尚未完成时保留编辑会话。
    private func handleIconClickWhileEditing(option: Bool, screen: NSScreen?) {
        switch IconClickWhileEditing.decide(enabled: preferences.enabled, pending: model?.editor.pendingID != nil) {
        case .ignore:
            model?.openSettings()
        case .yieldEditor:
            model?.yieldLayoutEditor()
            editorYieldTask?.cancel()
            editorYieldTask = Task { [weak self] in
                let deadline = ContinuousClock.now + IconClickWhileEditing.yieldTimeout
                while self?.isEditing == true {
                    guard ContinuousClock.now < deadline else {
                        FrostLog.sections.notice("""
                            Frost icon click dropped: the menu bar was still in editing state after \
                            \(IconClickWhileEditing.yieldTimeout, privacy: .public) (a move in progress?)
                            """)
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                self?.editorYieldTask = nil
                self?.handleIconClick(context: false, option: option, screen: screen)
            }
        }
    }

    @ObservationIgnored private var editorYieldTask: Task<Void, Never>?

    private func showMenu() {
        guard let iconItem, let button = iconItem.button else { return }
        let language = preferences.language
        let menu = NSMenu()
        menu.autoenablesItems = false
        permissions.refresh()
        if !isManagingMenuBar {
            // Unsupported macOS: say so first (one disabled item, the explanation as its subtitle). Permissions don't
            // help here, so no Grant Access.
            let notice = NSMenuItem(title: language.unsupported, action: nil, keyEquivalent: "")
            notice.subtitle = language.supportedVersions
            notice.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            notice.isEnabled = false
            menu.addItem(notice)
            menu.addItem(.separator())
        } else if !permissions.canManageItems {
            // 请求发出后，菜单回到同一份授权说明，避免通过第二个入口重复弹窗。
            let waiting = permissions.awaitingAccessibility
            let grant = NSMenuItem(
                title: waiting ? language.text("查看授权说明…", "View Access Instructions…")
                               : language.text("授权辅助功能…", "Allow Accessibility…"),
                action: waiting ? #selector(openSettings) : #selector(grantAccessibility), keyEquivalent: "")
            grant.target = self
            grant.image = NSImage(systemSymbolName: "accessibility", accessibilityDescription: nil)
            grant.toolTip = language.text("折栏需要辅助功能权限。", "FoldBar needs Accessibility access.")
            menu.addItem(grant)
            menu.addItem(.separator())
        }
        let settings = NSMenuItem(
            title: language.text("整理图标与设置…", "Organize Icons & Settings…"),
            action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        // Every item gets its own symbol so the titles line up (the system adds one automatically only to some
        // standard items, and only for some languages).
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        if let version = model?.updates.availableVersion {
            let update = NSMenuItem(title: language.text("发现新版本 v\(version)…", "New Version v\(version)…"),
                                    action: #selector(openUpdateRelease), keyEquivalent: "")
            update.target = self
            update.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            menu.addItem(update)
        }
        if isManagingMenuBar && preferences.enabled && permissions.canManageItems {
            let title = state == .collapsed ? language.text("显示全部", "Show All") : language.text("恢复收纳", "Hide Again")
            let reveal = NSMenuItem(title: title,
                                    action: #selector(toggleReveal), keyEquivalent: "")
            reveal.target = self
            reveal.isEnabled = !isEditing && model?.mover.isBusy == false
            menu.addItem(reveal)
        }
        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: language.quit,
            action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quit)
        iconItem.menu = menu
        button.performClick(nil)
        iconItem.menu = nil
    }

    /// While Frost posts a move's ⌘-drag (its mouse-down physically lands on the Frost icon, see `ItemMover`), the
    /// icon must not show a pressed highlight: the user clicked a tile in the Frost Bar, not the snowflake. Restored a
    /// little after the move, once the routed mouse-up has been handled too. The user's own clicks on the icon still
    /// work meanwhile (only the highlight is off).
    func suppressIconHighlight(_ suppressed: Bool) {
        guard let button = iconItem?.button, let cell = button.cell as? NSButtonCell else { return }
        highlightRestoreTask?.cancel()
        highlightRestoreTask = nil
        if suppressed {
            if savedHighlightsBy == nil { savedHighlightsBy = cell.highlightsBy }
            cell.highlightsBy = []
            button.highlight(false)
            return
        }
        highlightRestoreTask = Task { [weak self] in
            do { try await Task.sleep(for: Self.highlightRestoreDelay) } catch { return }
            guard let self, let saved = self.savedHighlightsBy else { return }
            self.savedHighlightsBy = nil
            self.highlightRestoreTask = nil
            cell.highlightsBy = saved
        }
    }

    @ObservationIgnored private var savedHighlightsBy: NSCell.StyleMask?
    @ObservationIgnored private var highlightRestoreTask: Task<Void, Never>?
    private static let highlightRestoreDelay: Duration = .milliseconds(300)

    @objc private func openSettings() { model?.openSettings() }

    @objc private func openUpdateRelease() { model?.updates.openRelease() }

    @objc private func grantAccessibility() { permissions.requestAccessibility() }

    // MARK: - Snowflake replicas on other displays

    /// A display was connected, disconnected or rearranged: the scanned menu bar (`scanner.menuBarDisplay`) and the
    /// replica frames (`scanner.replicaIconFrames`, used to recognize clicks on a snowflake replica) must be fresh, or
    /// the first click on a newly connected display's snowflake is missed. The new display's menu bar windows show up
    /// shortly after the notification, so rescan now and again a little later, then read ownership once more.
    private func rescanAfterDisplayChange() {
        updateDividerWidthsForDisplay()
        scanner.rescan()
        displayRescanTask?.cancel()
        displayRescanTask = Task { [weak self] in
            for delay: Duration in [.milliseconds(300), .seconds(1)] {
                do { try await Task.sleep(for: delay) } catch { return }
                self?.scanner.rescan()
            }
            self?.scanner.scheduleRescan(after: .zero, refreshOwnership: true)
        }
        FrostLog.sections.notice("display configuration changed (\(NSScreen.screens.count) display(s)); rescanning")
    }

    /// With more than one display, monitors the mouse (global: events on a replica belong to another window; local:
    /// events the system redelivers to the Frost icon); removes the monitors with a single display.
    private func updateReplicaClickMonitors() {
        let needed = NSScreen.screens.count > 1
        if needed, replicaClickMonitors.isEmpty {
            replicaClickMonitors.add(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp],
                                     global: { [weak self] event in self?.replicaMouseEvent(event, isLocal: false) },
                                     local: { [weak self] event in self?.replicaMouseEvent(event, isLocal: true) })
        } else if !needed, !replicaClickMonitors.isEmpty {
            replicaClickMonitors.removeAll()
            replicaClickTask?.cancel()
            replicaClickTask = nil
            replicaClicks = ReplicaClickDetector()
        }
    }

    private func replicaMouseEvent(_ event: NSEvent, isLocal: Bool) {
        let button: ReplicaClickDetector.Button
        switch event.type {
        case .leftMouseDown, .leftMouseUp: button = .left
        case .rightMouseDown, .rightMouseUp: button = .right
        default: return
        }
        let isDown = event.type == .leftMouseDown || event.type == .rightMouseDown
        if isDown {
            if isLocal {
                guard event.window === iconWindow, !Self.dropRedeliveredReplicaClicks else { return }
                replicaClicks.deliveredMouseDown(time: event.timestamp)
                return
            }
            // Global monitor events have no window, so `locationInWindow` is in screen coordinates (AppKit, bottom-left origin).
            let point = ScreenCoordinates.cgPoint(fromAppKit: event.locationInWindow)
            let control = event.modifierFlags.contains(.control), option = event.modifierFlags.contains(.option)
            var hit = replicaClicks.globalMouseDown(at: point, time: event.timestamp, button: button, control: control,
                                                    option: option, replicaIcons: scanner.replicaIconFrames)
            // A display connected moments ago: its replica may have appeared after the last rescan
            // (`rescanAfterDisplayChange`). A click in another display's menu bar that misses every known replica is
            // rare and cheap to double-check.
            let pointer = NSEvent.mouseLocation
            if !hit, isInMenuBar(pointer),
               let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }),
               (screen.displayID ?? 0) != iconDisplayID {
                scanner.rescan()
                hit = replicaClicks.globalMouseDown(at: point, time: event.timestamp, button: button, control: control,
                                                    option: option, replicaIcons: scanner.replicaIconFrames)
            }
            if hit {
                let active = iconDisplayID ?? 0
                FrostLog.sections.notice("mouse down on a Frost icon replica at (\(point.x), \(point.y)); active display \(active)")
            }
            return
        }
        guard replicaClicks.hasPendingClick else { return }
        replicaClicks.mouseUp(button: button, time: event.timestamp)
        replicaClickTask?.cancel()
        replicaClickTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(ReplicaClickDetector.grace) + .milliseconds(20)) } catch { return }
            await self?.fireReplicaClickIfDue()
        }
    }

    /// The click didn't reach the button within `grace` of mouse-up: wait (up to 0.5 s) for the real window to move
    /// to the clicked display, then handle it as a click.
    private func fireReplicaClickIfDue() async {
        guard let click = replicaClicks.due(now: ProcessInfo.processInfo.systemUptime) else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(500)
        while iconWindow?.screen?.displayID != click.displayID, clock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
        let current = iconWindow?.screen?.displayID ?? 0
        FrostLog.sections.notice(
            "click on the Frost icon replica on display \(click.displayID) did not reach the button; handling it (icon on display \(current))")
        let screen = NSScreen.screens.first { ($0.displayID ?? 0) == click.displayID } ?? iconWindow?.screen
        handleIconClick(context: click.isContextClick, option: click.option, screen: screen)
    }

    @objc private func quit() { NSApp.terminate(nil) }

}

/// The H / AH separator status items.
@MainActor
private final class SeparatorItem {
    enum Mode: Equatable {
        /// Wide push-out separator (`collapseWidth`): pushes everything to the left off screen.
        case pushOut
        /// `length = 0`, un-narrowed (16 pt): used for `alwaysHidden` while pushed off screen by `hidden` on macOS 26.
        /// Keeps the backing store minimal (~16 KB) while preserving safe off-screen drop geometry and replica parity.
        case compact
        /// `length = 0`, narrowed to 1 pt where possible (the system leaves a 16 pt gap by default).
        case zero
        /// Thin vertical line in the layout editor (`length = 8`).
        case line
    }

    static let pushOutLength: CGFloat = PushOutSeparator.maximumLength
    static let lineLength: CGFloat = 8
    /// What a divider takes when its section is revealed (macOS 27, `BoundedDivider.revealWidth`).
    static let revealLength: CGFloat = 0

    let item: NSStatusItem
    let companion: SeparatorItem?
    let companionName: String?
    private let backend: MenuBarBackend
    var mode: Mode? {
        didSet {
            companion?.mode = mode
            if mode != oldValue || mode == .zero { apply() }
        }
    }

    /// How wide this divider is when it pushes its section out: widest-display width on macOS 26 (`PushOutSeparator`),
    /// the bounded width on macOS 27 (`BoundedDivider`). Set by the owner before the mode is applied; a width change on
    /// an already collapsed divider is applied too (the display can change while the sections are collapsed).
    var collapseWidth: CGFloat = SeparatorItem.pushOutLength {
        didSet {
            companion?.collapseWidth = collapseWidth
            if mode == .pushOut, collapseWidth != oldValue { apply() }
        }
    }

    /// Ice's trick: the window's content view has the constraint
    /// `NSStatusBarContentView.width == button.superview.width + 16`,
    /// which leaves a 16 pt gap even at length 0. Deactivate it and set the window content width to 1. If it can't
    /// be found, keep the 16 pt.
    private var gapConstraint: NSLayoutConstraint?
    private var resizeObserver: NSObjectProtocol?
    private var reapplyTimes: [ContinuousClock.Instant] = []
    private var gaveUpNarrowing = false

    init(autosaveName: String, backend: MenuBarBackend = .windowList, paired: Bool = true,
         initialLength: CGFloat? = nil) {
        self.backend = backend
        companionName = backend == .accessibility && paired ? autosaveName + ".Pair" : nil
        companion = companionName.map { SeparatorItem(autosaveName: $0, backend: backend, paired: false) }
        let startLength = initialLength ?? (backend == .accessibility ? Self.lineLength : Self.pushOutLength)
        collapseWidth = backend == .accessibility ? Self.lineLength : (startLength > 0 ? startLength : Self.pushOutLength)
        item = NSStatusBar.system.statusItem(withLength: startLength)
        item.autosaveName = autosaveName
        item.isVisible = true
        if let button = item.button {
            (button.cell as? NSButtonCell)?.highlightsBy = []
        }
        if let window = item.button?.window {
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowDidResize() }
            }
        }
    }

    /// The button window's frame in CG coordinates.
    var cgFrame: CGRect? {
        item.button?.window.map { ScreenCoordinates.cgRect(fromAppKit: $0.frame) }
    }

    private func apply() {
        guard let mode, let button = item.button else { return }
        switch mode {
        case .pushOut:
            restoreGap()
            button.image = nil
            button.isEnabled = false
            item.length = collapseWidth
        case .compact:
            restoreGap()
            button.image = nil
            button.isEnabled = false
            item.length = 0
        case .line:
            restoreGap()
            button.image = Self.lineImage
            // Keep enabled, or the line is drawn in the faded disabled color; with no action, clicks do nothing.
            button.isEnabled = true
            item.length = Self.lineLength
        case .zero:
            button.image = nil
            button.isEnabled = false
            if backend == .accessibility {
                // The 26 constraint trick makes AppKit and AX disagree about the slot on 27. Keep the
                // measured narrow width so reacquisition and own-divider placement address the same item.
                restoreGap()
                item.length = BoundedDivider.editingWidth
                return
            }
            item.length = 0
            narrow()
        }
    }

    private func narrow() {
        guard !gaveUpNarrowing, let button = item.button, let window = button.window else { return }
        if gapConstraint == nil {
            gapConstraint = window.contentView?.constraintsAffectingLayout(for: .horizontal)
                .first { $0.secondItem === button.superview }
        }
        guard let gapConstraint else { return }
        gapConstraint.isActive = false
        var size = window.frame.size
        size.width = 1
        window.setContentSize(size)
    }

    private func restoreGap() {
        guard let gapConstraint, !gapConstraint.isActive else { return }
        gapConstraint.isActive = true
    }

    /// The system may restore the window to 16 pt when it re-lays out the menu bar: narrow it again in `.zero`.
    /// If the system reverts it more than 10 times within 1 second, give up narrowing (keep 16 pt) to avoid fighting it.
    private func windowDidResize() {
        guard backend == .windowList, mode == .zero, !gaveUpNarrowing,
              let width = item.button?.window?.frame.width, width > 1 else { return }
        let now = ContinuousClock.now
        reapplyTimes = reapplyTimes.filter { now - $0 < .seconds(1) } + [now]
        if reapplyTimes.count > 10 {
            gaveUpNarrowing = true
            restoreGap()
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.mode == .zero else { return }
                self.narrow()
            }
        }
    }

    /// 1 pt x 14 pt rounded vertical line whose color follows the appearance (`secondaryLabelColor`).
    static let lineImage: NSImage = {
        let image = NSImage(size: NSSize(width: 1, height: 14), flipped: false) { rect in
            NSColor.secondaryLabelColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 0.5, yRadius: 0.5).fill()
            return true
        }
        image.isTemplate = false
        return image
    }()
}
