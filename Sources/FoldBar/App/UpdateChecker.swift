import AppKit
import Foundation
import FrostCore
import Observation

/// 每次启动或用户主动检查时才查询 GitHub 的正式发布。检查状态仅保留在内存中。
@MainActor @Observable
final class UpdateChecker {
    enum State: Equatable, Sendable {
        case idle
        case checking
        case upToDate
        case available(String)
        case failed
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let state: String
            let size: Int
        }
    }

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private(set) var state: State = .idle

    var availableVersion: String? {
        if case .available(let version) = state { return version }
        return nil
    }

    /// 启动与手动检查共享同一请求。临时会话限制总请求时间，不保存 Cookie 或磁盘缓存。
    func check() async {
        guard state != .checking else { return }
        state = .checking
        FrostLog.updates.notice("checking GitHub release")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: URL(string: "https://api.github.com/repos/im-fan/FoldBar/releases/latest")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("FoldBar", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                state = .failed
                FrostLog.updates.error("GitHub release request failed, HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                return
            }
            state = Self.evaluate(data: data, currentVersion: currentVersion)
            switch state {
            case .upToDate:
                FrostLog.updates.notice("no newer release")
            case .available(let version):
                FrostLog.updates.notice("newer release v\(version, privacy: .public)")
            default:
                FrostLog.updates.error("invalid release or missing installation archive")
            }
        } catch {
            state = .failed
            FrostLog.updates.error("release check failed, code \((error as NSError).code)")
        }
    }

    /// 正式标签约定为 v主.次.修订号；仅在新版包含已上传的 arm64 安装包时提供下载入口。
    nonisolated static func evaluate(data: Data, currentVersion: String) -> State {
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease, release.tag_name.hasPrefix("v"),
              let installed = versionParts(currentVersion) else { return .failed }
        let latest = String(release.tag_name.dropFirst())
        guard let remote = versionParts(latest) else { return .failed }
        guard installed.lexicographicallyPrecedes(remote) else { return .upToDate }
        guard release.assets.contains(where: {
            $0.name == "FoldBar-macOS-arm64.zip" && $0.state == "uploaded" && $0.size > 0
        }) else { return .failed }
        return .available(latest)
    }

    private nonisolated static func versionParts(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    /// 仅打开已校验版本对应的固定仓库页面，由用户选择下载安装。
    func openRelease() {
        guard let version = availableVersion else { return }
        let url = URL(string: "https://github.com/im-fan/FoldBar/releases/tag/v\(version)")!
        NSWorkspace.shared.open(url)
    }
}
