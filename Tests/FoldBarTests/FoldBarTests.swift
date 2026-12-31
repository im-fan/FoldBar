import AppKit
import Foundation
import Testing
@testable import FrostCore
@testable import FoldBar

/// 仅使用合成数据，测试不需要 AX 权限或真实程序坞。
struct FoldBarTests {
    @MainActor @Test func languageSurvivesRelaunchWithoutChangingLayout() throws {
        let suite = "FoldBarTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("圆点", forKey: "badge")
        defaults.set(true, forKey: "enabled")
        defaults.set(true, forKey: "singleRow")
        let initial = Preferences(defaults: defaults)
        #expect(initial.language == .chinese)
        initial.language = .english
        let reopened = Preferences(defaults: defaults)
        #expect(reopened.language == .english)
        #expect(reopened.badgeMode == .dot)
        #expect(reopened.enabled && reopened.singleRow)
        #expect(reopened.language.badgeMode(reopened.badgeMode) == "Dot")
        reopened.language = .chinese
        #expect(Preferences(defaults: defaults).language == .chinese)
        #expect(defaults.string(forKey: "badge") == "圆点")
    }

    @Test func releaseVersionsCompareNumerically() throws {
        let data = try releaseData(tag: "v0.1.15")
        #expect(UpdateChecker.evaluate(data: data, currentVersion: "0.1.9") == .available("0.1.15"))
        #expect(UpdateChecker.evaluate(data: data, currentVersion: "0.1.14") == .available("0.1.15"))
        #expect(UpdateChecker.evaluate(data: data, currentVersion: "0.1.15") == .upToDate)
        #expect(UpdateChecker.evaluate(data: data, currentVersion: "0.1.16") == .upToDate)
        #expect(UpdateChecker.evaluate(data: data, currentVersion: "1.0.0") == .upToDate)
    }

    @Test func onlyPublishedInstallableReleasesOfferUpdates() throws {
        for data in [
            try releaseData(tag: "v0.1.15", draft: true),
            try releaseData(tag: "v0.1.15", prerelease: true),
            try releaseData(tag: "v0.1.15-beta"),
            try releaseData(tag: "v0.1.+15"),
            try releaseData(tag: "v0.1.15", asset: "Source.zip"),
            try releaseData(tag: "v0.1.15", assetState: "open"),
            try releaseData(tag: "v0.1.15", size: 0),
            Data("invalid JSON".utf8)
        ] {
            #expect(UpdateChecker.evaluate(data: data, currentVersion: "0.1.14") == .failed)
        }
        let valid = try releaseData(tag: "v0.1.15")
        #expect(UpdateChecker.evaluate(data: valid, currentVersion: "unknown") == .failed)
    }

    private func releaseData(tag: String, draft: Bool = false, prerelease: Bool = false,
                             asset: String = "FoldBar-macOS-arm64.zip", assetState: String = "uploaded",
                             size: Int = 1024) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "tag_name": tag, "draft": draft, "prerelease": prerelease,
            "assets": [["name": asset, "state": assetState, "size": size]]
        ])
    }

    @Test func localizedDrawerActions() {
        let zh = AppLanguage.chinese, en = AppLanguage.english
        #expect(zh.label("Mail", badge: .count(7), action: zh.toMenuBar) == "Mail，角标 7，移回菜单栏")
        #expect(en.label("Mail", badge: .count(7), action: en.toMenuBar) == "Mail, Badge 7, Move to Menu Bar")
        #expect(zh.label("Mail", badge: nil, action: zh.toDrawer) == "Mail，放入抽屉")
        #expect(en.label("Mail", badge: nil, action: en.toDrawer) == "Mail, Move to Drawer")
        #expect(en.label(en.appName, badge: .dot) == "FoldBar, Notification")
    }

    @Test func fixedMenuBarItemsDoNotTakeAppSlots() {
        let keyboard = sample(5, bundle: "com.apple.TextInputMenuAgent")
        let fixed = [keyboard, sample(6, bundle: "local.foldbar.FoldBar")]
        let bar: MenuBarLayout = [.visible: [sample(3), keyboard, sample(4), fixed[1]], .hidden: [sample(9)]]
        #expect(bar.menuBarApps.map(\.id) == [3, 4])
        #expect(bar.drawerItems.map(\.id) == [9])
        #expect(ItemFallbackAppearance.symbol(for: keyboard) == "keyboard")
        let empty: MenuBarLayout = [.visible: fixed, .hidden: [sample(9)]]
        #expect(empty.menuBarApps.isEmpty)
        let controls = FrostControlWindows(icon: 6, hiddenSeparator: 7, alwaysHiddenSeparator: 8)
        #expect(DropResolver.destination(dragging: sample(9), to: .visible, index: 0,
                                         layout: empty, controls: controls) == .leftOf(keyboard.id))
    }

    @Test func moveLastIconOutAndBack() {
        let controls = FrostControlWindows(icon: 1, hiddenSeparator: 2, alwaysHiddenSeparator: 3)
        let item = sample(4)
        let initial: MenuBarLayout = [.visible: [], .alwaysHidden: [item], .hidden: []]
        #expect(DropResolver.destination(dragging: item, to: .visible, index: 0,
                                         layout: initial, controls: controls) == .rightOf(1))
        let pinned = LayoutReconciler.moving(item.id, to: .visible, at: 0, in: initial)
        #expect(pinned.drawerItems.isEmpty)
        #expect(pinned[.visible] == [item])
        #expect(DropResolver.destination(dragging: item, to: .hidden, index: 0,
                                         layout: pinned, controls: controls) == .leftOf(2))
        let restored = LayoutReconciler.moving(item.id, to: .hidden, at: 0, in: pinned)
        #expect(restored[.visible] == [])
        #expect(restored.drawerItems == [item])
        for fixed in [sample(1), sample(5, bundle: "com.apple.controlcenter"), sample(6, bundle: "local.foldbar.FoldBar")] {
            #expect(DropResolver.destination(dragging: fixed, to: .hidden, index: 0,
                                             layout: pinned, controls: controls) == nil)
        }
    }

    @Test func commandClickDoesNotCaptureOtherShortcuts() {
        #expect(CommandClick.matches(.command))
        #expect(CommandClick.matches([.command, .capsLock]))
        for flags: NSEvent.ModifierFlags in [[], .option, .control, [.command, .shift], [.command, .option],
                                            [.command, .control]] {
            #expect(!CommandClick.matches(flags))
        }
    }

    @Test func commandDragAndProtectedIconsStayOutOfDrawer() {
        let frame = CGRect(x: 900, y: 0, width: 38, height: 33)
        let point = CGPoint(x: 919, y: 16)
        let app = sample(4).with(frame: frame)
        var click = CommandClick()
        click.begin(app, at: point)
        #expect(click.finish(at: CGPoint(x: 920, y: 17)) == app)
        #expect(click.finish(at: point) == nil)
        click.begin(app, at: point)
        click.track(CGPoint(x: 930, y: 16))
        #expect(click.finish(at: point) == nil)
        click.begin(app, at: CGPoint(x: 901, y: 12))
        #expect(click.finish(at: CGPoint(x: 899, y: 12)) == nil)
        for blocked in [sample(5, bundle: "com.apple.Spotlight"), sample(6, bundle: "local.foldbar.FoldBar"),
                        app.with(frame: frame, isOnScreen: false)] {
            click.begin(blocked.with(frame: frame), at: point)
            #expect(!click.isTracking)
        }
    }

    @Test func discardInactiveSpaceCopiesBeforeGeometryMatching() {
        let icon = CGRect(x: 1120, y: 0, width: 38, height: 33)
        let real = CGRect(x: -642, y: 0, width: 38, height: 33)
        let shifted = CGRect(x: -636, y: 0, width: 32, height: 33)
        let slots = [icon, icon, shifted, real, real].enumerated().map {
            RawStatusWindow(windowID: UInt32($0.offset + 1), frame: $0.element, title: "", isOnScreen: false)
        }
        let spaces: [UInt32: [Int]] = [1: [42], 3: [12], 5: [42]]
        let active = StatusWindowParser.selectSpace(slots, icon: icon) { spaces[$0] ?? [] }
        #expect(active.map(\.windowID) == [1, 5])
        #expect(StatusWindowParser.selectSpace(slots, icon: icon) { _ in [] } == slots)
    }

    @Test func badgeSignals() {
        #expect(AppBadge(label: nil) == nil)
        #expect(AppBadge(label: " \n") == nil)
        #expect(AppBadge(label: "0") == nil)
        #expect(AppBadge(label: " 37 ") == .count(37))
        #expect(AppBadge(label: "９") == .count(9))
        #expect(AppBadge(label: "99+")?.text == "99+")
        #expect(AppBadge(label: "100")?.text == "99+")
        #expect(AppBadge(label: "●") == .dot)
        #expect(AppBadge(label: "同步 30%") == .dot)
    }

    @Test func dockHelperMatchesParent() {
        let url = URL(fileURLWithPath: "/Applications/My App.app/Contents/Helpers/Agent.app")
        #expect(DockBadgeReader.appPath(url) == "/Applications/My App.app")
    }

    @Test func drawerOrderAndWrap() {
        #expect(IconClickWhileEditing.decide(enabled: true, pending: false) == .yieldEditor)
        #expect(IconClickWhileEditing.decide(enabled: false, pending: false) == .ignore)
        #expect(IconClickWhileEditing.decide(enabled: true, pending: true) == .ignore)
        let layout: MenuBarLayout = [.visible: [sample(1)], .hidden: [sample(3)], .alwaysHidden: [sample(2)]]
        #expect(layout.drawerItems.map(\.id) == [2, 3])
        #expect(FlowRows.pack(Array(repeating: 40, count: 8), maxWidth: 216, spacing: 4) == [0..<5, 5..<8])
        #expect(InsertionIndex.compute(dropX: 150, tileMidXs: [38, 118, 198], draggedIndex: 0) == 1)
    }

    @Test func duplicatesAreCollapsedBeforeOwnershipMatching() throws {
        let display = MenuBarDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), menuBarHeight: 33)
        let frames = [CGRect(x: 895, y: 0, width: 38, height: 33), CGRect(x: 933, y: 0, width: 38, height: 33)]
        let windows: [RawStatusWindow] = (0..<6).map { (i: Int) in
            let frame = frames[i < 4 ? 0 : 1]
            return RawStatusWindow(windowID: UInt32(10 + i), frame: frame, title: "", isOnScreen: i == 2)
        }
        let row = try #require(MenuBarDisplayResolver.resolve(windows: windows, displays: [display],
                                                               mainDisplayID: 1, controls: nil, previous: [10, 15]))
        #expect(row.windows.map(\.windowID) == [12, 15])
        let owners = frames.enumerated().map { index, frame in
            AXItemInfo(bundleID: "test.app", pid: 1234, frame: frame, description: nil, identityKey: "idx:\(index)")
        }
        let matched = AXItemMatcher.consensusOwnership(before: row.windows, after: row.windows, axItems: owners)
        let refreshed = AXItemMatcher.merging(matched, into: [10: owners[0]])
        #expect(refreshed.count == 2)
        #expect(refreshed[10] == nil)
        #expect(refreshed[12]?.identityKey == "idx:0")
        #expect(refreshed[15]?.identityKey == "idx:1")
    }

    @Test func collapsedBarUsesCurrentDividerAndDropsShiftedCopies() throws {
        func window(_ id: UInt32, _ x: CGFloat, _ width: CGFloat) -> RawStatusWindow {
            RawStatusWindow(windowID: id, frame: CGRect(x: x, y: 0, width: width, height: 33),
                            title: "", isOnScreen: id == 1)
        }
        let icon = window(1, 1275, 38), wide = window(2, -717, 1528), compact = window(3, -733, 16)
        let display = MenuBarDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), menuBarHeight: 33)
        let frames = FrostControlFrames(icon: icon.frame, hidden: wide.frame, alwaysHidden: compact.frame)
        let windows = [wide, compact, icon, window(4, 811, 38), window(5, -771, 38),
                       window(6, -703, 1528), window(7, -719, 16), window(8, 825, 38), window(9, -757, 38)]
        let result = try #require(MenuBarDisplayResolver.resolve(windows: windows, displays: [display],
                                                                  mainDisplayID: 1, controls: frames))
        #expect(result.windows.map(\.windowID) == [5, 3, 2, 4, 1])
        let controls = try #require(FrostControlLocator.locate(in: result.windows, frames: frames))
        #expect(controls.hiddenSeparator == 2)
        let positions = ItemMover.frames(of: result.windows)
        #expect(ItemMover.isInDrawer(5, controls: controls, frames: positions))
        #expect(!ItemMover.isSatisfied(5, .leftOf(2), frames: positions))
        #expect(!ItemMover.isInDrawer(4, controls: controls, frames: positions))
        #expect(!ItemMover.isInDrawer(1, controls: controls, frames: positions))
        let reversed = FrostControlFrames(icon: icon.frame, hidden: compact.frame, alwaysHidden: wide.frame)
        #expect(FrostControlLocator.locate(in: result.windows, frames: reversed) == nil)
    }

    @Test func reachableDrawerDividerRequiresActualHiddenPlacementAfterCollapse() {
        let controls = FrostControlWindows(icon: 1, hiddenSeparator: 2, alwaysHiddenSeparator: 3)
        var frames: [CGWindowID: CGRect] = [
            1: CGRect(x: 2991, y: -95, width: 24, height: 24),
            2: CGRect(x: 2840, y: -95, width: 16, height: 24),
            3: CGRect(x: 800, y: -95, width: 1922, height: 24),
            4: CGRect(x: 2756, y: -95, width: 84, height: 24),
            5: CGRect(x: 2756, y: 0, width: 84, height: 24),
            6: CGRect(x: 2856, y: -95, width: 84, height: 24)
        ]
        #expect(ItemMover.isBeforeHiddenSeparator(4, controls: controls, frames: frames))
        #expect(!ItemMover.isBeforeHiddenSeparator(5, controls: controls, frames: frames))
        #expect(!ItemMover.isBeforeHiddenSeparator(6, controls: controls, frames: frames))
        #expect(!ItemMover.isInDrawer(4, controls: controls, frames: frames))
        frames[2] = CGRect(x: 918, y: -95, width: 1922, height: 24)
        frames[4] = CGRect(x: 834, y: -95, width: 84, height: 24)
        frames[5] = CGRect(x: 834, y: 0, width: 84, height: 24)
        #expect(ItemMover.isInDrawer(4, controls: controls, frames: frames))
        #expect(!ItemMover.isInDrawer(5, controls: controls, frames: frames))
        #expect(!ItemMover.isInDrawer(1, controls: controls, frames: frames))
    }

    @Test func reidentifiesOnlyTheUniqueOriginalAfterWindowRecreation() {
        let original = sample(20, bundle: "test.menu")
        let recreated = sample(21, bundle: "test.menu")
        let other = sample(22, bundle: "test.other")
        let restarted = MenuBarItem(windowID: 23, frame: .zero, isOnScreen: true, windowTitle: "",
                                     bundleID: "test.menu", pid: 4567, axDescription: nil, identityKey: "main")
        #expect(ItemMover.sameMovableItem(original, among: [other, recreated]) == recreated)
        #expect(ItemMover.sameMovableItem(original, among: [original, recreated]) == nil)
        #expect(ItemMover.sameMovableItem(original, among: [other, restarted]) == nil)
        #expect(ItemMover.sameMovableItem(original, among: [other]) == nil)
    }

    @Test func pinChecksTheVisibleSideWithoutLooseningDragOrder() {
        let controls = FrostControlWindows(icon: 1, hiddenSeparator: 2, alwaysHiddenSeparator: 3)
        let positions: [UInt32: CGRect] = [
            1: CGRect(x: 1163, y: 0, width: 38, height: 33),
            2: CGRect(x: -604, y: 0, width: 1528, height: 33),
            3: CGRect(x: -734, y: 0, width: 16, height: 33),
            4: CGRect(x: 924, y: 0, width: 38, height: 33),
            5: CGRect(x: 962, y: 0, width: 38, height: 33),
            6: CGRect(x: 962, y: 80, width: 38, height: 33),
            7: CGRect(x: -642, y: 0, width: 38, height: 33)
        ]
        #expect(ItemMover.isOnMenuBar(5, controls: controls, frames: positions))
        #expect(!ItemMover.isSatisfied(5, .leftOf(4), frames: positions))
        for id: UInt32 in [1, 2, 3, 6, 7] {
            #expect(!ItemMover.isOnMenuBar(id, controls: controls, frames: positions))
        }
    }

    @Test func onlyUnpinnedAppsEnterDrawer() {
        let system = sample(5, bundle: "com.apple.Spotlight")
        let entry = sample(6, bundle: "local.foldbar.FoldBar")
        let layout: MenuBarLayout = [.visible: [sample(1), sample(2), system, entry], .hidden: [sample(3)], .alwaysHidden: [sample(4)]]
        let first = NewItemPlacement.decide(layout: layout, known: nil, considered: [])
        #expect(first.toMove.map(\.id) == [1, 2])
        let next = NewItemPlacement.decide(layout: layout, known: [sample(1).identity!], considered: [])
        #expect(next.toMove.map(\.id) == [2])
        let controls = FrostControlWindows(icon: entry.id, hiddenSeparator: 7, alwaysHiddenSeparator: 8)
        #expect(DropResolver.destination(dragging: entry, to: .hidden, index: 0, layout: layout, controls: controls) == nil)
        let arranged = ArrangedLayout.layout(of: [sample(1), sample(2), entry, system], own: controls.all) {
            $0.id == 1 ? .visible : nil
        }
        #expect(arranged.drawerItems.map(\.id) == [2])
        #expect(arranged[.visible]?.map(\.id) == [1, 5])
    }

    private func sample(_ id: UInt32, bundle: String? = nil) -> MenuBarItem {
        MenuBarItem(windowID: id, frame: .zero, isOnScreen: true, windowTitle: "",
                    bundleID: bundle ?? "test.app\(id)", pid: 1234, axDescription: nil, identityKey: "main")
    }
}
