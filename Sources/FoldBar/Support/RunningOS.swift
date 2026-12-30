import AppKit
import FrostCore
import SwiftUI

/// What this launch of Frost can do with the menu bar, decided once (`PlatformSupport`), and the notice shown when
/// that is nothing at all.
enum RunningOS {
    /// Environment variable `FROST_TEST_UNSUPPORTED_OS=1` (Debug builds, VM testing only): behave as on an
    /// unsupported macOS version, so the notice-only mode can be exercised in the macOS 26 VM.
    #if DEBUG
    private static let simulated = ProcessInfo.processInfo.environment["FROST_TEST_UNSUPPORTED_OS"] == "1"
    #else
    private static let simulated = false
    #endif

    /// The backend for the running macOS (26: window list; 27: Accessibility; anything else: notice only).
    static let backend = PlatformSupport.backend(osVersion: ProcessInfo.processInfo.operatingSystemVersion,
                                                 simulateUnsupported: simulated)

    /// Whether Frost manages the menu bar in this process.
    static var isMenuBarSupported: Bool { backend.managesMenuBar }

    static let usesSystemProtectionOverride = PlatformSupport.usesSystemProtectionOverride(
        osVersion: ProcessInfo.processInfo.operatingSystemVersion)
}
