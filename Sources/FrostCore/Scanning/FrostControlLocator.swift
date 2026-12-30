import CoreGraphics

/// Locates Frost's own three control items in the scan results.
///
/// `button.window.windowNumber` is not a CG windowID (it is `k << 32`; converting it overflows and crashes), so
/// items are matched by frame: the app layer converts `button.window.frame` from AppKit to CG coordinates
/// (`y = primaryScreenMaxY - frame.maxY`) and passes it in. If no frame matches, falls back to window title ==
/// autosaveName, an optional extra: titles are empty without Screen Recording, and the frame match needs none.
public enum FrostControlLocator {
    public static let iconTitle = "FoldBarIcon"
    public static let hiddenSeparatorTitle = "FoldBarHiddenSeparator"
    public static let alwaysHiddenSeparatorTitle = "FoldBarAlwaysHiddenSeparator"

    /// Frame match tolerance: midX and width both within ±2 pt.
    public static let tolerance: CGFloat = 2

    /// 只在本次扫描的同一行定位三个控件。切换空间或收起时，旧窗口仍存在也可能已是副本。
    static func locate(in windows: [RawStatusWindow], frames: FrostControlFrames) -> FrostControlWindows? {
        guard let icon = MenuBarDisplayResolver.control(in: windows, frame: frames.icon, title: iconTitle),
              let hidden = MenuBarDisplayResolver.control(in: windows, frame: frames.hidden, title: hiddenSeparatorTitle),
              let always = MenuBarDisplayResolver.control(in: windows, frame: frames.alwaysHidden, title: alwaysHiddenSeparatorTitle),
              always.windowID != icon.windowID, hidden.windowID != icon.windowID,
              always.frame.minX < hidden.frame.minX, hidden.frame.maxX <= icon.frame.minX + tolerance
        else { return nil }
        return FrostControlWindows(icon: icon.windowID, hiddenSeparator: hidden.windowID,
                                   alwaysHiddenSeparator: always.windowID)
    }
}
