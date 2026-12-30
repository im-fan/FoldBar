import AppKit
import FrostCore
import SwiftUI

// Menu bar item appearance shared by the layout editor and the Frost Bar: name, app icon cache, glyph view.

extension MenuBarItem {
    /// Tooltip / accessibility name: the AX description for system items (e.g. "Wi-Fi"), the app name otherwise.
    @MainActor func displayName(_ language: AppLanguage) -> String {
        let systemOwners: Set<String> = ["com.apple.controlcenter", "com.apple.systemuiserver"]
        let description = axDescription.flatMap { $0.isEmpty ? nil : $0 }
        if let bundleID, systemOwners.contains(bundleID) {
            return description ?? windowTitle
        }
        let appName = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
        return appName ?? description ?? bundleID ?? language.text("未识别", "Unknown")
    }

    /// VoiceOver label: the app name followed by the item's own description or title when it has one that says more
    /// (several items of one app are otherwise indistinguishable), e.g. "Weather — Partly Cloudy".
    @MainActor func accessibilityName(_ language: AppLanguage) -> String {
        let name = displayName(language)
        guard let detail = axDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty,
              detail != name else { return name }
        return String(localized: "\(name) — \(detail)",
                      comment: "VoiceOver label of a menu bar icon: the app name, then the icon's own description")
    }
}

/// App icons cached by bundle ID, shown for items without a capture (no Screen Recording, hidden by the notch or not
/// captured yet).
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()
    private let icons = NSCache<NSString, NSImage>()
    private init() { icons.countLimit = 64 }

    func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let cached = icons.object(forKey: bundleID as NSString) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons.setObject(icon, forKey: bundleID as NSString)
        return icon
    }
}

/// 编辑器与抽屉共用本机图标，不采集菜单栏像素。
struct ItemGlyph: View {
    let item: MenuBarItem
    var size: CGFloat = 26
    var appIcon: NSImage? { AppIconCache.shared.icon(for: item.bundleID) }
    var body: some View {
        if symbol != nil || appIcon != nil {
            fallbackIcon(size: size)
        } else {
            Image(systemName: "questionmark.square.dashed").frame(width: size, height: size)
        }
    }
}

extension ItemGlyph {
    /// A system item's symbol (e.g. Wi-Fi: its owner, Control Center, has one icon for all of them), else the app icon.
    private var symbol: String? { ItemFallbackAppearance.symbol(for: item) }

    @ViewBuilder fileprivate func fallbackIcon(size: CGFloat) -> some View {
        if let symbol {
            Image(systemName: symbol)
                .font(.system(size: size * 0.8, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
        } else if let appIcon {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        }
    }
}
