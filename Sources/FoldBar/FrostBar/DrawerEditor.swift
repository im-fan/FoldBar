import FrostCore
import SwiftUI

/// 抽屉内直接双向换组。只列出可操作项，保留窗口编辑器的排序、授权和完整设置。
struct DrawerEditor: View {
    let model: FrostBarModel
    private var editor: LayoutEditorModel { model.app.editor }
    private var language: AppLanguage { model.app.preferences.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(language.moveIcons).font(.headline)
                if !editor.hasSettled && editor.phase == .ready {
                    ProgressView().controlSize(.small).accessibilityLabel(language.loading)
                }
                Spacer()
                Button { Task { await editor.undo() } } label: {
                    Label(language.undo, systemImage: "arrow.uturn.backward")
                }.disabled(!editor.canUndo || !editor.hasSettled)
                Button(language.done) { model.setArranging(false) }
                    .buttonStyle(.borderedProminent).disabled(editor.pendingID != nil)
            }
            Divider()
            if editor.phase.isFailure {
                Text(language.cannotLocate).foregroundStyle(.secondary)
            } else if editor.phase != .ready {
                ProgressView(language.loading).controlSize(.small)
            } else {
                let snapshot = editor.layout
                let top = snapshot[.visible, default: []].filter { editor.canMove($0) }
                let drawer = snapshot.drawerItems.filter { editor.canMove($0) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        band(top, inDrawer: false)
                        Divider()
                        band(drawer, inDrawer: true)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: max(100, model.maxHeight - 126))
                .fixedSize(horizontal: false, vertical: true)
                .disabled(!editor.hasSettled || editor.pendingID != nil)
            }
            if let error = editor.errorMessage {
                Text(error).font(.callout).foregroundStyle(.red)
            } else if editor.pendingID != nil {
                Text(language.moving).foregroundStyle(.secondary)
            }
        }
        .frame(width: min(324, model.maxWidth - 24))
    }

    /// 按当前分组显示操作方向，空组保留标题，方便把最后一个图标放回。
    private func band(_ items: [MenuBarItem], inDrawer: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(inDrawer ? language.drawer : language.menuBar,
                      systemImage: inDrawer ? "tray" : "menubar.rectangle").fontWeight(.medium)
                Text("\(items.count)").monospacedDigit()
                Spacer()
                if !items.isEmpty {
                    Text(inDrawer ? language.text("点按移回菜单栏 ↑", "Click to move up ↑")
                                  : language.text("点按放入抽屉 ↓", "Click to move down ↓"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 4)], spacing: 4) {
                ForEach(items) { item in
                    MoveTile(item: item, inDrawer: inDrawer, model: model.app)
                }
            }
        }
    }
}
