import FrostCore
import Observation
import SwiftUI

@Observable
@MainActor
final class FrostBarModel {
    let app: AppModel
    var maxWidth: CGFloat = 640
    var maxHeight: CGFloat = 400
    var hovered: CGWindowID?
    var notice: String?
    private(set) var isArranging = false

    /// 仅在用户主动切换时启停编辑。普通浏览、收起面板不重复创建编辑会话。
    func setArranging(_ active: Bool) {
        guard active != isArranging else { return }
        hovered = nil
        notice = nil
        isArranging = active
        app.editor.setEditorVisible(active)
    }

    var isPresented = false
    private(set) var isActive = false
    var items: [MenuBarItem] { isActive && app.permissions.canManageItems ? app.drawerItems : [] }

    init(app: AppModel) { self.app = app }
    func setActive(_ active: Bool) { isActive = active }
}

enum FrostBarMetrics {
    static let inset: CGFloat = 40
    static let topInset = PanelPlacement.defaultGap
}

@MainActor
struct FrostBarActions {
    let activate: (MenuBarItem, ForwardedClick) -> Void
    let openSettings: () -> Void
}

/// Root view of the panel; derives its state from the model.
struct FrostBarView: View {
    let model: FrostBarModel
    let actions: FrostBarActions

    var body: some View {
        TopTrailingPin {
            FrostBarContent(model: model, actions: actions)
        }
        .transaction { if !model.isActive { $0.disablesAnimations = true } }
    }
}

/// Lays its content out at its ideal size, pinned to the top-trailing corner (where the panel hangs from the menu bar
/// and the Frost icon), whatever size the hosting view has: when the content's size changes, it never moves. The
/// panel window can be larger than the content (it shrinks after a section has faded out) or, for a frame, smaller (it
/// grows as soon as AppKit learns the new size); a plain frame would center content larger than the view, drawing it
/// shifted for a frame, or animate its position when the change is animated (⌥-click), sliding the whole panel.
/// Its ideal size (the hosting view's intrinsic size, which sizes the window) is the content's.
private struct TopTrailingPin: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: proposal.height ?? ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            subview.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing,
                          proposal: ProposedViewSize(size))
        }
    }
}
