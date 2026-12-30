import FrostCore
import SwiftUI

/// 整理窗口和抽屉共用的换组按钮。仅锁定项在名称旁显示锁，移动方向由悬停提示说明。
struct MoveTile: View {
    let item: MenuBarItem
    let inDrawer: Bool
    let model: AppModel
    var iconSize: CGFloat = 28

    var body: some View {
        let editor = model.editor
        let language = model.preferences.language
        let movable = editor.canMove(item)
        let action = movable ? (inDrawer ? language.toMenuBar : language.toDrawer)
            : language.text("系统保留或无法唯一识别", "Managed by macOS or not uniquely identified")
        let badge = inDrawer ? model.sections.badgeValues[item.id] : nil
        let name = item.accessibilityName(language)
        Button {
            Task { await editor.move(item, drawer: !inDrawer) }
        } label: {
            VStack(spacing: 5) {
                BadgedGlyph(item: item, badge: badge, size: iconSize)
                    .overlay { if editor.pendingID == item.id { ProgressView().controlSize(.small) } }
                HStack(spacing: 2) {
                    if !movable {
                        Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary)
                    }
                    Text(item.displayName(language)).lineLimit(1).truncationMode(.tail)
                }.font(.system(size: 11))
            }
            .frame(width: 76, height: 64)
            .background(Color.accentColor.opacity(editor.hoveredItem == item.id ? 0.12 : 0),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("\(name) · \(action)")
        .accessibilityLabel(language.label(name, badge: badge, action: action))
        .onHover { inside in
            if inside && movable { editor.hoveredItem = item.id }
            else if editor.hoveredItem == item.id { editor.hoveredItem = nil }
        }
        .disabled(!movable)
    }
}
