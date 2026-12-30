import CoreGraphics
import Foundation

public struct RawStatusWindow: Hashable, Sendable {
    public let windowID: CGWindowID
    public let frame: CGRect
    public let title: String
    public let isOnScreen: Bool
    /// CG 窗口的宿主，常为控制中心。它只能用于选择副本，不能代替 AX 归属。
    public let hostPID: pid_t?

    public init(windowID: CGWindowID, frame: CGRect, title: String, isOnScreen: Bool, hostPID: pid_t? = nil) {
        self.windowID = windowID
        self.frame = frame
        self.title = title
        self.isOnScreen = isOnScreen
        self.hostPID = hostPID
    }
}

public enum StatusWindowParser {
    /// kCGStatusWindowLevel
    public static let statusWindowLayer = 25

    public static func parse(_ infos: [[String: Any]]) -> [RawStatusWindow] {
        infos.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == statusWindowLayer,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return nil }
            return RawStatusWindow(
                windowID: CGWindowID(number),
                frame: frame,
                title: info[kCGWindowName as String] as? String ?? "",
                isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
                hostPID: info[kCGWindowOwnerPID as String] as? pid_t
            )
        }
    }

    // macOS 26 的控制中心会保留不属于任何桌面空间的副本。旧副本甚至能和别的
    // 应用原件重合，按窗口编号或坐标选择有可能移动邻居。接口不可用时沿用几何识别。
    private typealias CopySpaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let copySpaces: CopySpaces? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSCopySpacesForWindows") else { return nil }
        return unsafeBitCast(symbol, to: CopySpaces.self)
    }()

    /// 单屏以折栏入口所在空间为准。多屏保留各屏副本供跨屏点击定位。
    static func inMenuBarSpace(_ windows: [RawStatusWindow], icon: CGRect) -> [RawStatusWindow] {
        guard let copySpaces else { return windows }
        let connection = CGSMainConnectionID()
        func spaces(_ id: CGWindowID) -> [Int] {
            // mask 7 包含普通桌面、全屏及系统空间。仅查询菜单栏窗口。
            copySpaces(connection, 7, [id] as CFArray)?.takeRetainedValue() as? [Int] ?? []
        }
        return selectSpace(windows, icon: icon, spaces: spaces)
    }

    /// 入口在空间切换中可能暂时没有归属，此时不丢弃整条菜单栏。
    static func selectSpace(_ windows: [RawStatusWindow], icon: CGRect,
                            spaces: (CGWindowID) -> [Int]) -> [RawStatusWindow] {
        let ids = Set(windows.filter { $0.frame == icon }.flatMap { spaces($0.windowID) })
        guard !ids.isEmpty else { return windows }
        return windows.filter { $0.isOnScreen || !ids.isDisjoint(with: spaces($0.windowID)) }
    }

    /// Reads all of the system's current status bar windows (including off-screen ones). Copies the description of
    /// every window in the session (hundreds; about 6 ms measured on a desktop with ~440 windows): polling loops that
    /// already know which windows they watch use `windows(withIDs:)` instead.
    public static func currentWindows() -> [RawStatusWindow] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return parse(list)
    }

    /// The current state of the given status bar windows only (the same fields as `currentWindows()`, including
    /// off-screen windows; windows that no longer exist are left out). About ten times cheaper than
    /// `currentWindows()` for a handful of windows (0.6 ms vs. 6 ms measured), which matters in loops polling every
    /// 16–25 ms on the main thread.
    public static func windows<IDs: Collection>(withIDs ids: IDs) -> [RawStatusWindow] where IDs.Element == CGWindowID {
        // A CFArray of window IDs stored as raw pointer values (no retain / release callbacks); ID 0 doesn't exist.
        let pointers: [UnsafeRawPointer?] = ids.filter { $0 != 0 }.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard !pointers.isEmpty else { return [] }
        let array = pointers.withUnsafeBufferPointer { buffer in
            CFArrayCreate(kCFAllocatorDefault, UnsafeMutablePointer(mutating: buffer.baseAddress), buffer.count, nil)
        }
        return parse(CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]] ?? [])
    }
}
