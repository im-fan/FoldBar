# FoldBar · A macOS menu bar manager for Apple Silicon

**FoldBar (折栏)** keeps frequently used Mac menu bar icons visible and puts the rest in a drawer that can wrap across rows. **Command-click** an app icon to move it between the menu bar and the drawer. Click normally to open its original menu.

[简体中文](README.md) · [Download for Apple Silicon](https://github.com/im-fan/FoldBar/releases/latest/download/FoldBar-macOS-arm64.zip) · [Release notes and checksums](https://github.com/im-fan/FoldBar/releases/latest) · [Build from source](#build-from-source) · [Report an issue](https://github.com/im-fan/FoldBar/issues)

![FoldBar illustration showing pinned menu bar icons, a drawer with numeric and dot badges, and the Command-click shortcut.](assets/foldbar.svg)

> **Free for personal, noncommercial use only.** See the [FoldBar license](LICENSE) for the terms covering the published source and app. The binary is self-signed and has not been notarized by Apple.

## Will FoldBar work on my Mac?

| Feature | v0.1.15 |
| --- | --- |
| Processor | Apple Silicon M-series Macs, native arm64. No Intel build |
| macOS | Tested on macOS 26.7 with one display. The macOS 27 backend and multi-display setups are unverified |
| Layout | Compact dark glass drawer with single-row and wrapping layouts. Drag to reorder |
| Badges | Counts, dots or off, based on available Dock badges |
| Permissions | Accessibility for managing icons. No Screen Recording permission needed |
| Language and startup | Simplified Chinese by default. English and Launch at Login are available in settings |
| Updates | GitHub Release check at launch and a manual check and download link in settings |
| Implementation | Swift, AppKit and SwiftUI. No external SwiftPM dependencies or account. Core menu bar functions work offline. Update checks use GitHub |

## Installation

1. Download `FoldBar-macOS-arm64.zip` and `SHA256SUMS.txt` from [Releases](https://github.com/im-fan/FoldBar/releases/latest). Run the command below in the folder containing both files.
2. Unzip the archive and move `FoldBar.app` to Applications. Quit other menu bar managers before opening FoldBar. Look for the tray icon in the menu bar.
3. Select **English** at the bottom of the settings window. Choose **Request Access** and allow FoldBar under **System Settings → Privacy & Security → Accessibility** only if you trust the app.
4. Review the layout and click **Enable Drawer**. Eligible third-party icons go into the drawer by default. System icons and the FoldBar entry stay visible.

```sh
shasum -a 256 -c SHA256SUMS.txt
```

**If macOS cannot verify the developer**, this build has a local signing certificate and no Apple Developer ID or notarization. A checksum verifies that files match, but cannot establish publisher identity. You can review and build the source yourself. See Apple’s guidance on [safely opening apps](https://support.apple.com/en-us/102445) and [granting Accessibility access](https://support.apple.com/guide/mac-help/mh43185/mac).

## How to hide and restore menu bar icons

| Action | Shortcut or control |
| --- | --- |
| Hide an app icon | Hold ⌘ through the end of a click on the icon in the menu bar |
| Pin it back to the menu bar | Open the drawer and ⌘-click the icon |
| Open the original app menu | Click the icon. Right-click and Option-click depend on the app |
| Reorder icons | Right-click the FoldBar menu bar entry, choose Organize Icons & Settings, and drag icons. Use ⌘Z to undo and ⌘R to refresh |
| Temporarily reveal all icons | Option-click the FoldBar entry in the menu bar |
| Change layout, badges, language or login behavior | Use the controls at the bottom of settings. The window opens on the current desktop |

Keep live readings like network speed and timers in the menu bar. Move occasional tools to the drawer. Choose **Wrap** for multiple rows or **Single Row** to scroll horizontally.

## Frequently asked questions

### Does FoldBar record my screen or read my messages?

No. FoldBar uses Accessibility to identify, move and activate status items. It displays local app icons and system symbols. When badges are enabled, it reads badge labels from the Dock. It does not read message bodies. Set Badges to Off to stop reading badge labels.

### Why is a badge missing or shown as a dot?

FoldBar uses the value an app exposes through the Dock. Numeric labels are capped at `99+`. Text alerts become dots. Zero or missing labels stay blank. When the drawer is closed, its menu bar icon only shows a summary dot. A count painted exclusively inside an app or its menu bar icon may be unavailable.

### Why can’t I move a particular icon?

FoldBar keeps system items, its own entry and ambiguous items protected. When an off-screen hide fails, FoldBar tries a temporarily visible divider and confirms that the original icon is hidden before saving. If the menu bar is hidden in full screen, return to a normal desktop, make the menu bar visible and click **Refresh**. Some third-party menus handle clicks differently.

### How do I check for a new version?

FoldBar checks the latest published GitHub Release in the background at launch. The bottom of the settings window displays the installed version and a **Check for Updates** button. When a newer arm64 installer is available, settings and the FoldBar entry’s context menu provide a link to its Release page. Download and replace the app manually. Offline menu bar management continues to work.

### Do I need to grant Accessibility access again after updating?

Updates from the same signing identity on the same Mac normally retain access. Changing signers, switching from an old ad-hoc build or building your own copy may require a new grant. If access is enabled but FoldBar still asks for it, verify the copy running from Applications and replace only the outdated FoldBar entry in Accessibility settings.

### How do I remove FoldBar?

Turn off Launch at Login if enabled. Choose **Quit FoldBar** from settings or the entry’s context menu, then move the app to the Trash. macOS may retain your icon order.

## Build from source

The tested toolchain uses an Apple Silicon Mac, Swift 6.4, the macOS 27 SDK and Command Line Tools. To build [v0.1.15](https://github.com/im-fan/FoldBar/releases/tag/v0.1.15), run these commands.

```sh
git clone --branch v0.1.15 https://github.com/im-fan/FoldBar.git
cd FoldBar
./Tools/test.sh
./Tools/setup-local-signing.sh
./build.sh
```

- The one-time setup creates a self-signed code-signing certificate and a non-exportable key in your default keychain. Check the key name `FoldBar Local Code Signing` and the requesting tool `codesign` in any keychain prompt. Later builds reuse this identity.
- To use your own signing identity, skip setup and set `FOLDBAR_SIGN_IDENTITY` to its 40-character certificate fingerprint. Keep private keys, passwords and certificates out of version control.
- The build stops if an installed copy in Applications uses a different certificate. If you intend to switch to a local build, quit the installed version and move it out of Applications for safekeeping first. You may need to grant access to the new build once.
- Outputs are `dist/FoldBar.app` and `dist/FoldBar-macOS-arm64.zip`. Building does not install or launch FoldBar or request Accessibility access.

## License and credits

Maintained by [im-fan](https://github.com/im-fan). FoldBar’s original code, modifications, documentation and artwork are available for personal, noncommercial use only. Commercial use requires separate written permission. See [LICENSE](LICENSE).

Menu bar handling, window management and icon movement build on [Frost by Kyle Zhang](https://github.com/frostbar/frost/tree/443ff5c640d783e631b0ed20ee26e3327f21e794). The upstream code retains its [MIT license](Resources/Frost-MIT.txt) and the rights granted under it.

When [reporting an issue](https://github.com/im-fan/FoldBar/issues), include the macOS version, chip, display count and steps to reproduce. Redact accounts, notifications and private app details in screenshots.
