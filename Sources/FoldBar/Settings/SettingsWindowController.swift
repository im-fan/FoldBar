import AppKit
import FrostCore
import ServiceManagement
import SwiftUI

/// 单个设置窗口管理编辑会话，关窗或最小化时归还菜单栏。
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let model: AppModel
    private let editor: LayoutEditorModel

    init(model: AppModel) {
        self.model = model
        editor = model.editor
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 704, height: 520),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = model.preferences.language.appName
        window.titlebarAppearsTransparent = true
        // 复用窗口时只随这次打开移动到当前桌面，也允许在其他应用的全屏空间中显示。
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 620, height: 492)
        window.center()
    }

    /// 设置窗口关闭时释放视图树，避免后台响应每次图标和角标更新。
    func show() {
        if !(window.contentView is NSHostingView<SettingsView>) {
            window.contentView = NSHostingView(rootView: SettingsView(model: model, editor: editor) { [weak self] in
                self?.window.close()
            })
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        editor.setEditorVisible(true)
        WindowActivation.bringToFront(window)
    }

    func windowDidBecomeKey(_ notification: Notification) { editor.windowDidBecomeKey() }
    func windowDidMiniaturize(_ notification: Notification) { editor.setEditorVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { editor.setEditorVisible(true) }
    func windowWillClose(_ notification: Notification) {
        editor.setEditorVisible(false)
        window.contentView = nil
    }
    var hasPendingMove: Bool { editor.pendingID != nil }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !hasPendingMove }
}

private struct SettingsView: View {
    let model: AppModel
    let editor: LayoutEditorModel
    let close: () -> Void
    private var language: AppLanguage { model.preferences.language }

    private var ready: Bool { model.isMenuBarSupported && editor.phase == .ready }

    var body: some View {
        VStack(spacing: 16) {
            header
            content
            VStack(spacing: 8) {
                options
                updateRow
            }
            footer
        }
        .padding(.horizontal, 24).padding(.top, 12).padding(.bottom, 16)
        .frame(minWidth: 620, minHeight: 492)
        .background(Color.primary.opacity(0.025).ignoresSafeArea())
    }

    private var headerHint: String {
        if !ready { return language.text("菜单栏与抽屉", "Menu Bar & Drawer") }
        return model.preferences.enabled
            ? language.text("点按图标切换位置，拖动调整顺序。", "Click an icon to move it. Drag to reorder.")
            : language.text("预览分组，点击「启用收纳」后生效。", "Choose Enable Drawer to apply this layout.")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(ready ? language.text("整理图标", "Organize Icons") : language.settings)
                    .font(.title2.bold())
                Text(headerHint).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if ready {
                Button { Task { await editor.undo() } } label: {
                    Label(language.undo, systemImage: "arrow.uturn.backward")
                }.keyboardShortcut("z").disabled(!editor.canUndo || !editor.hasSettled)
                Button { Task { await editor.refreshItems() } } label: {
                    Label(language.text("刷新", "Refresh"), systemImage: "arrow.clockwise")
                }.keyboardShortcut("r").disabled(!editor.hasSettled || editor.pendingID != nil)
                    .help(language.text("重新识别菜单栏图标", "Rescan menu bar icons"))
            }
        }
    }

    @ViewBuilder private var content: some View {
        if !model.isMenuBarSupported {
            notice(language.unsupported, detail: language.supportedVersions)
        } else {
            switch editor.phase {
            case .needsPermission:
                if model.permissions.awaitingAccessibility {
                    notice(language.text("等待系统授权", "Waiting for Access"),
                           detail: language.text("请在系统设置中允许 FoldBar 使用辅助功能。授权后会自动显示菜单栏图标。",
                                                 "Allow FoldBar in System Settings under Accessibility. Your icons will appear automatically."))
                } else {
                    notice(language.text("允许折栏整理菜单栏", "Let FoldBar Organize Your Menu Bar"),
                           detail: language.text("辅助功能用于识别和移动图标、打开菜单，以及读取程序坞角标。折栏不读取消息正文，也不需要录屏权限。",
                                                 "Accessibility lets FoldBar identify and move icons, open menus and read Dock badges. It never reads messages or records your screen."))
                }
            case .loading:
                ProgressView(language.loading).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .controlsMissing, .noWindows:
                notice(language.cannotLocate,
                       detail: language.text("请显示系统菜单栏，检查辅助功能权限。如有其他菜单栏管理工具，请先暂停它们。折栏会自动刷新。",
                                             "Show the menu bar, check Accessibility access and pause other menu bar managers. FoldBar refreshes automatically."))
            case .ready:
                let snapshot = editor.layout
                group(snapshot.menuBarApps, drawer: false, fixed: snapshot[.visible, default: []].filter { !$0.isMovable })
                group(snapshot.drawerItems, drawer: true)
            }
        }
    }

    /// 只将应用计入可排序区域。系统项和折栏入口始终在右侧，不能作为拖动源。
    private func group(_ items: [MenuBarItem], drawer: Bool, fixed: [MenuBarItem] = []) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: drawer ? "tray.fill" : "menubar.rectangle")
                    .foregroundStyle(Color.accentColor).frame(width: 18)
                Text(drawer ? language.drawer : language.menuBar).font(.headline)
                Text("\(items.count)").font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.primary.opacity(0.065), in: Capsule())
                Spacer()
                Text(drawer ? language.text("点按移回菜单栏", "Click to move to the menu bar")
                            : language.text("点按放入抽屉", "Click to move to the drawer"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(items) { item in
                            let tile = MoveTile(item: item, inDrawer: drawer, model: model, iconSize: 34)
                            if editor.canMove(item) {
                                tile.draggable(editor.token(for: item)) { ItemGlyph(item: item, size: 34) }
                            } else {
                                tile
                            }
                        }
                        if items.isEmpty {
                            Text(language.text("拖动图标到这里", "Drag icons here")).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                        if !drawer {
                            Spacer(minLength: 8)
                            fixedItems(fixed)
                        }
                    }
                    .frame(minWidth: geometry.size.width - 16, minHeight: geometry.size.height, alignment: .leading)
                    .contentShape(Rectangle())
                    .dropDestination(for: String.self, isEnabled: editor.pendingID == nil) { tokens, session in
                        guard let token = tokens.first else { return }
                        let x = session.location.x
                        Task { await editor.receive(token, drawer: drawer, dropX: x) }
                    }.padding(.horizontal, 8)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .frame(minHeight: 78)
            .background(Color.accentColor.opacity(drawer ? 0.045 : 0))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .background(panel)
            .disabled(!editor.hasSettled || editor.pendingID != nil)
        }
    }

    /// 固定项保留悬停和 VoiceOver 说明，不为每个系统图标重复显示锁和截断的名称。
    private func fixedItems(_ items: [MenuBarItem]) -> some View {
        HStack(spacing: 16) {
            Divider().frame(height: 44)
            VStack(spacing: 5) {
                HStack(spacing: 9) {
                    Image(systemName: "tray").help(language.appName).accessibilityLabel(language.appName)
                    ForEach(items) { item in
                        ItemGlyph(item: item, size: 17)
                            .help(item.accessibilityName(language))
                            .accessibilityLabel(item.accessibilityName(language))
                    }
                }.frame(height: 34)
                Label(language.text("固定在菜单栏", "Fixed in menu bar"), systemImage: "lock.fill")
                    .font(.system(size: 11))
            }
            .foregroundStyle(.secondary).padding(.trailing, 10)
        }
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.09)))
    }

    /// 常用偏好和语言、登录项各自对齐。授权或识别期间仍可调整通用设置。
    private var options: some View {
        @Bindable var preferences = model.preferences
        return HStack(spacing: 0) {
            if ready {
                VStack(spacing: 0) {
                    setting(language.text("抽屉布局", "Layout"), icon: "rectangle.grid.2x2") {
                        Picker(language.text("抽屉布局", "Layout"), selection: $preferences.singleRow) {
                            Text(language.text("自动换行", "Wrap")).tag(false)
                            Text(language.text("单行", "Single Row")).tag(true)
                        }
                    }
                    Divider()
                    setting(language.text("消息角标", "Badges"), icon: "app.badge") {
                        Picker(language.text("消息角标", "Badges"), selection: $preferences.badgeMode) {
                            ForEach(BadgeMode.allCases, id: \.self) { Text(language.badgeMode($0)).tag($0) }
                        }
                    }
                    .help(language.text("角标跟随程序坞。无数字的提示显示圆点。", "Badges follow the Dock. Alerts without a number show a dot."))
                }.padding(.horizontal, 16)
                Divider().frame(height: 68)
            }
            VStack(spacing: 0) {
                setting(language.text("语言", "Language"), icon: "globe") {
                    Picker(language.text("语言", "Language"), selection: $preferences.language) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                }
                Divider()
                setting(language.text("登录时自动启动", "Launch at Login"), icon: "power") {
                    Toggle(language.text("登录时自动启动", "Launch at Login"),
                           isOn: Binding(get: { editor.loginStatus == .enabled }, set: editor.setLaunchAtLogin))
                        .toggleStyle(.switch).controlSize(.small).fixedSize()
                }
            }.padding(.horizontal, 16)
        }
        .pickerStyle(.segmented)
        .background(panel)
    }

    /// 检查入口始终可用，包含未授权和图标识别中的状态。网络结果使用当前界面语言。
    private var updateRow: some View {
        let updates = model.updates
        return HStack(spacing: 10) {
            Text(language.text("当前版本 v\(updates.currentVersion)", "Version v\(updates.currentVersion)"))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            switch updates.state {
            case .idle: EmptyView()
            case .checking:
                ProgressView().controlSize(.small)
                Text(language.text("正在检查…", "Checking…")).foregroundStyle(.secondary)
            case .upToDate:
                Label(language.text("已是最新版本", "Up to date"), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            case .available(let version):
                Text(language.text("发现新版本 v\(version)", "New version v\(version)"))
                    .foregroundStyle(Color.accentColor)
                Button(language.text("下载更新", "Download Update"), action: updates.openRelease)
            case .failed:
                Text(language.text("检查失败，请重试", "Check failed. Try again."))
                    .foregroundStyle(.secondary)
            }
            Button(language.text("检查新版本", "Check for Updates")) {
                Task { await updates.check() }
            }.disabled(updates.state == .checking)
        }
        .font(.callout)
        .frame(minHeight: 24)
    }

    private func setting<Control: View>(_ label: String, icon: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            Text(label).fixedSize()
            Spacer(minLength: 2)
            control().labelsHidden()
        }
        .frame(maxWidth: .infinity, minHeight: 44)
    }

    /// 操作反馈占用快捷键提示的位置，保持退出与完成按钮的位置稳定。
    private var footer: some View {
        HStack(spacing: 12) {
            Button(language.quit) { NSApp.terminate(nil) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let error = editor.errorMessage {
                Text(error).foregroundStyle(.red).lineLimit(2)
            } else if editor.pendingID != nil {
                ProgressView().controlSize(.small)
                Text(language.moving).foregroundStyle(.secondary)
            } else if editor.loginStatus == .requiresApproval {
                Button(language.text("前往系统设置允许登录时启动", "Allow launch at login in System Settings"),
                       action: SMAppService.openSystemSettingsLoginItems).buttonStyle(.link)
            } else if ready && editor.hasSettled && editor.unresolvedCount > 0 {
                Text(language.text("另有 \(editor.unresolvedCount) 项暂未识别，点「刷新」重试",
                                   "Unidentified icons · \(editor.unresolvedCount). Click Refresh to retry."))
                    .font(.callout).foregroundStyle(.secondary)
            } else if ready && model.preferences.enabled {
                Text(language.text("⌘ 单击菜单栏或抽屉中的应用图标可直接换组",
                                   "⌘-click an app in the menu bar or drawer to move it"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if ready {
                Button {
                    if !model.preferences.enabled { model.preferences.enabled = true }
                    close()
                } label: {
                    Text(model.preferences.enabled ? language.done : language.text("启用收纳", "Enable Drawer"))
                        .frame(minWidth: 54)
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!editor.hasSettled || editor.pendingID != nil || model.mover.isBusy)
            } else {
                Button(language.text("关闭", "Close"), action: close).keyboardShortcut(.cancelAction)
            }
        }
    }

    /// 在系统仍未认可当前副本时，提供手动更新旧授权的路径。
    private func notice(_ title: String, detail: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "menubar.rectangle").font(.system(size: 34)).foregroundStyle(.blue)
            Text(title).font(.title3.bold())
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480)
            if model.isMenuBarSupported {
                if editor.phase == .needsPermission && !model.permissions.awaitingAccessibility {
                    HStack {
                        Button(language.text("打开系统设置", "Open System Settings"), action: editor.openAccessibilitySettings)
                        Button(language.text("请求授权", "Request Access"), action: editor.grantAccessibility).buttonStyle(.borderedProminent)
                    }
                } else {
                    Button(language.text("打开系统设置", "Open System Settings"), action: editor.openAccessibilitySettings).buttonStyle(.borderedProminent)
                }
                if editor.phase == .needsPermission && !RunningOS.usesSystemProtectionOverride {
                    Text(language.text("如果开关已打开，授权可能仍指向旧签名。请在「辅助功能」中用「−」移除旧的 FoldBar，再用「+」添加当前应用并开启。",
                                       "If access is already on, it may be tied to an older signature. In Accessibility, remove the old FoldBar with −, then use + to add this copy and enable it."))
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480)
                    Button(language.text("在访达中显示当前应用", "Show This Copy in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }.buttonStyle(.link)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
