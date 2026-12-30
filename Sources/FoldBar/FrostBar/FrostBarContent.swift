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
        Group {
            if model.isArranging {
                DrawerEditor(model: model)
            } else {
                browsing
            }
        }
        .padding(12)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 7)
        .opacity(model.isPresented ? 1 : 0)
        .offset(y: model.isPresented || reduceMotion ? 0 : -4)
        .padding(.horizontal, FrostBarMetrics.inset)
        .padding(.top, FrostBarMetrics.topInset).padding(.bottom, FrostBarMetrics.inset)
        .onChange(of: model.isPresented) { _, show in
            if !show { model.hovered = nil; focusedID = nil }
        }
    }

    /// 单行按可用宽度横向滚动，多行每行最多五项，高度超出屏幕再纵向滚动。
    private var browsing: some View {
        let items = model.items
        let loading = items.isEmpty && !model.app.scanner.hasReadOwnership && model.app.permissions.canManageItems
        let single = model.app.preferences.singleRow
        let available = max(44, model.maxWidth - 24)
        let limit = single ? available : min(available, 216)
        let widths = Array(repeating: CGFloat(40), count: items.count)
        let rows = FlowRows.pack(widths, maxWidth: limit, spacing: 4)
        let width = min(limit, max(208, CGFloat(items.count * 44 - 4)))
        let height = min(max(40, model.maxHeight - 70), CGFloat(rows.count * 44 - 4))
        return VStack(alignment: .leading, spacing: 6) {
            ScrollViewReader { proxy in
                Group {
                    if loading {
                        ProgressView(language.loading).controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: 42)
                    } else if items.isEmpty {
                        Text(model.app.permissions.canManageItems ? language.text("抽屉里还没有图标", "The drawer is empty")
                             : language.text("请先授权辅助功能", "Allow Accessibility first"))
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 42)
                    } else if single {
                        ScrollView(.horizontal) {
                            HStack(spacing: 4) { ForEach(items) { tile($0) } }
                        }
                        .scrollBounceBehavior(.basedOnSize).frame(height: 46)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(rows, id: \.lowerBound) { range in
                                    HStack(spacing: 4) { ForEach(items[range]) { tile($0) } }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize).frame(height: height)
                    }
                }
                .onMoveCommand { direction in
                    select(direction, items: items, columns: single ? items.count : rows.first?.count ?? 1)
                }
                .onChange(of: focusedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            if let notice = model.notice ?? model.app.editor.errorMessage {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 8) {
                let current = items.first { $0.id == (model.hovered ?? focusedID) }
                let title = loading ? language.drawer : "\(language.drawer) · \(items.count)"
                Text(current?.accessibilityName(language) ?? title)
                    .lineLimit(1).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    focusedID = nil
                    model.setArranging(true)
                } label: {
                    Label(language.moveIcons, systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(.plain).fixedSize().foregroundStyle(Color.accentColor)
                .disabled(!model.app.permissions.canManageItems)
                Button(action: actions.openSettings) { Label(language.settings, systemImage: "gearshape") }
                    .labelStyle(.iconOnly).buttonStyle(.plain).help(language.settings)
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 3).frame(height: 20)
        }
        .frame(width: width)
        .disabled(model.app.editor.isQuickMoving)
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
        return Button {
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
                .frame(width: 40, height: 40).contentShape(Rectangle())
                .overlay {
                    if model.app.editor.pendingID == item.id { ProgressView().controlSize(.small) }
                }
                .background(.primary.opacity(model.hovered == item.id ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).accessibilityLabel(label)
        .help(label + " · " + language.text("⌘ 单击移回菜单栏", "⌘-click to move to the menu bar"))
        .focusable().focused($focusedID, equals: item.id).id(item.id)
        .onKeyPress(.return) {
            actions.activate(item, .primary)
            return .handled
        }
        .onHover { inside in
            if inside { model.hovered = item.id } else if model.hovered == item.id { model.hovered = nil }
        }
    }
}
