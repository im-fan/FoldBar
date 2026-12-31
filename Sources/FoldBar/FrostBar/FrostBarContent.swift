import AppKit
import FrostCore
import SwiftUI

/// 小圆点与数字共用角标位置，字体宽度不影响图标命中区和换行。
struct BadgedGlyph: View {
    let item: MenuBarItem
    let badge: AppBadge?
    var size: CGFloat = 28

    var body: some View {
        ItemGlyph(item: item, size: size)
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Group {
                        if let text = badge.text {
                            Text(text).font(.system(size: 10, weight: .bold, design: .rounded))
                                .monospacedDigit().padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                                .foregroundStyle(.white)
                        } else {
                            Circle().fill(.red).frame(width: 9, height: 9)
                        }
                    }
                    .background(.red, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.95), lineWidth: 1))
                    .offset(x: 5, y: -3).allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
    }
}

struct FrostBarContent: View {
    let model: FrostBarModel
    let actions: FrostBarActions
    @FocusState private var focusedID: CGWindowID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var language: AppLanguage { model.app.preferences.language }

    var body: some View {
        browsing
            .padding(.horizontal, FrostBarMetrics.horizontalPadding)
            .padding(.vertical, FrostBarMetrics.verticalPadding)
            // 原生玻璃保留背景模糊，以深色外观与黑色染色保证浅色桌面上也有深色质感。
            .glassEffect(.regular.tint(.black.opacity(0.5)),
                         in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .shadow(color: .black.opacity(0.23), radius: 12, y: 5)
            .opacity(model.isPresented ? 1 : 0)
            .offset(y: model.isPresented || reduceMotion ? 0 : -4)
            .padding(.horizontal, FrostBarMetrics.inset)
            .padding(.top, FrostBarMetrics.topInset).padding(.bottom, FrostBarMetrics.inset)
            .onChange(of: model.isPresented) { _, show in
                if !show { model.hovered = nil; focusedID = nil }
            }
            .onChange(of: model.app.editor.isQuickMoving) { _, moving in
                if moving { model.notice = nil }
            }
    }

    /// 单行按可用宽度横向滚动，多行每行最多五项，高度超出屏幕再纵向滚动。
    private var browsing: some View {
        let items = model.items
        let loading = items.isEmpty && !model.app.scanner.hasReadOwnership && model.app.permissions.canManageItems
        let single = model.app.preferences.singleRow
        let tileWidth = FrostBarMetrics.tileWidth
        let tileHeight = FrostBarMetrics.tileHeight
        let spacing = FrostBarMetrics.tileSpacing
        let available = max(tileWidth, model.maxWidth - 2 * FrostBarMetrics.horizontalPadding)
        let rowLimit = 5 * tileWidth + 4 * spacing
        let limit = single ? available : min(available, rowLimit)
        let widths = Array(repeating: tileWidth, count: items.count)
        let rows = FlowRows.pack(widths, maxWidth: limit, spacing: spacing)
        let notice = model.notice ?? model.app.editor.errorMessage
        let minimumWidth: CGFloat = items.isEmpty || notice != nil ? 208 : tileWidth
        let contentWidth = max(tileWidth, CGFloat(items.count) * (tileWidth + spacing) - spacing)
        let width = min(limit, max(minimumWidth, contentWidth))
        let noticeSpace: CGFloat = notice == nil ? 0 : 34
        let heightLimit = max(tileHeight, model.maxHeight - 2 * FrostBarMetrics.verticalPadding - noticeSpace)
        let rowsHeight = max(tileHeight, CGFloat(rows.count) * (tileHeight + spacing) - spacing)
        let height = min(heightLimit, rowsHeight)
        // 宽度足够时不再为水平滚动条预留高度。需要滚动时保留原来的 6 pt 间隙。
        let singleHeight = tileHeight + (contentWidth > width ? 6 : 0)
        return VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                Group {
                    if loading {
                        ProgressView(language.loading).controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: tileHeight)
                    } else if items.isEmpty {
                        Text(model.app.permissions.canManageItems ? language.text("抽屉里还没有图标", "The drawer is empty")
                             : language.text("请先授权辅助功能", "Allow Accessibility first"))
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: tileHeight)
                    } else if single {
                        ScrollView(.horizontal) {
                            HStack(spacing: spacing) { ForEach(items) { tile($0) } }
                        }
                        .scrollBounceBehavior(.basedOnSize).frame(height: singleHeight)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: spacing) {
                                ForEach(rows, id: \.lowerBound) { range in
                                    HStack(spacing: spacing) { ForEach(items[range]) { tile($0) } }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize).frame(height: height)
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: items.map(\.id))
                .onChange(of: items.map(\.id)) { _, ids in
                    if let hovered = model.hovered, !ids.contains(hovered) { model.hovered = nil }
                    if let focusedID, !ids.contains(focusedID) { self.focusedID = nil }
                }
                .onMoveCommand { direction in
                    guard !model.app.editor.isQuickMoving else { return }
                    select(direction, items: items, columns: single ? items.count : rows.first?.count ?? 1)
                }
                .onChange(of: focusedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(width: width)
    }

    /// 键盘与视觉布局使用同一列数，最后一行不足一列时就近选择。
    private func select(_ direction: MoveCommandDirection, items: [MenuBarItem], columns: Int) {
        guard !items.isEmpty else { return }
        let selected = items.firstIndex { $0.id == (focusedID ?? model.hovered) }
        model.hovered = nil
        guard let selected else { focusedID = items.first?.id; return }
        let index: Int
        switch direction {
        case .left: index = max(0, selected - 1)
        case .right: index = min(items.count - 1, selected + 1)
        case .up: index = selected >= columns ? selected - columns : selected
        case .down:
            let nextRow = (selected / columns + 1) * columns
            index = nextRow < items.count ? min(items.count - 1, selected + columns) : selected
        @unknown default: return
        }
        focusedID = items[index].id
    }

    /// ⌘ 单击常驻原件，不再转发点击。其余点击沿用应用原菜单。
    private func tile(_ item: MenuBarItem) -> some View {
        let badge = model.app.sections.badgeValues[item.id]
        let label = language.label(item.accessibilityName(language), badge: badge)
        let moving = model.app.editor.quickMove?.itemID == item.id
        return Button {
            guard !model.app.editor.isQuickMoving else { return }
            // AXPress 和键盘启动不一定有鼠标事件，不能借用刚刚结束的模拟 ⌘ 拖动。
            let event = NSApp.currentEvent
            let flags = event?.modifierFlags ?? []
            if let event, event.type == .leftMouseUp, event.window is FrostBarPanel,
               CommandClick.matches(flags), !SyntheticEvents.isPostedByFrost(event) {
                model.notice = nil
                Task { await model.app.editor.commandMove(item, intoDrawer: false) }
            } else {
                actions.activate(item, flags.contains(.option) ? .primaryWithOption : .primary)
            }
        } label: {
            BadgedGlyph(item: item, badge: badge)
                .opacity(moving ? 0.35 : 1)
                .frame(width: FrostBarMetrics.tileWidth, height: FrostBarMetrics.tileHeight)
                .overlay {
                    if moving { ProgressView().controlSize(.small).accessibilityHidden(true) }
                }
        }
        .buttonStyle(DrawerTileStyle(selected: moving ||
            (!model.app.editor.isQuickMoving && (model.hovered ?? focusedID) == item.id)))
        .disabled(model.app.editor.isQuickMoving)
        .accessibilityLabel(label)
        .accessibilityValue(moving ? language.moving : "")
        .transition(.opacity)
        .help(label + " · " + language.text("⌘ 单击移回菜单栏", "⌘-click to move to the menu bar"))
        // 由 DrawerTileStyle 表达焦点，系统矩形焦点环会和圆角高亮叠加。
        .focusable().focusEffectDisabled()
        .focused($focusedID, equals: item.id).id(item.id)
        .onKeyPress(.return) {
            guard !model.app.editor.isQuickMoving else { return .handled }
            actions.activate(item, .primary)
            return .handled
        }
        .onHover { inside in
            guard !model.app.editor.isQuickMoving else { return }
            if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
        }
    }
}

/// 使用适合深色玻璃的半透明高亮统一鼠标悬停、键盘焦点和按下反馈。
private struct DrawerTileStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = selected || configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let fillOpacity = configuration.isPressed ? 0.26 : (selected ? 0.16 : 0)
        return configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .background(Color.white.opacity(fillOpacity), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(highlighted ? 0.17 : 0), lineWidth: 0.5)
                .allowsHitTesting(false))
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
    }
}
