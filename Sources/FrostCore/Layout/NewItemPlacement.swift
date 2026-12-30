import CoreGraphics
import Foundation

/// 无历史分组的第三方图标默认收进抽屉。已安排的图标交给 SectionKeeper 复位。
public enum NewItemPlacement {
    public struct Decision: Equatable, Sendable {
        /// Icons newly marked as seen (no move needed).
        public var learned: Set<ItemIdentity> = []
        /// 尚在顶部、需要放进抽屉的新图标。
        public var toMove: [MenuBarItem] = []
        /// The updated set of considered windows.
        public var considered: Set<CGWindowID> = []
    }

    /// A stable identity needs the real owner and its AX-derived key (`MenuBarItem.identity`); nil while unresolved.
    public static func identity(of item: MenuBarItem) -> ItemIdentity? {
        item.identity
    }

    /// `layout` must be a trustworthy layout (collapsed, not editing: on a crowded notched display while expanded,
    /// items that don't fit get placed left of AH).
    public static func decide(layout: MenuBarLayout, known: Set<ItemIdentity>?,
                              considered: Set<CGWindowID>) -> Decision {
        let items = MenuBarSection.leftToRight.flatMap { layout[$0, default: []] }
        var decision = Decision(considered: considered)
        let known = known ?? []
        let visible = Set(layout[.visible, default: []].map(\.id))
        let counts = Dictionary(items.compactMap(\.identity).map { ($0, 1) }, uniquingKeysWith: +)
        for item in items {
            guard !considered.contains(item.id), item.canArrange, let identity = item.identity,
                  counts[identity] == 1 else { continue }
            if !known.contains(identity), visible.contains(item.id) {
                decision.toMove.append(item)
            } else {
                if !known.contains(identity) { decision.learned.insert(identity) }
                decision.considered.insert(item.id)
            }
        }
        return decision
    }

    /// Persistence format (version 2): a JSON array of `{bundleID, key}` (sorted by bundleID, then key, for stable
    /// contents).
    public static func encode(_ identities: Set<ItemIdentity>) throws -> Data {
        try JSONEncoder().encode(identities.sorted { ($0.bundleID, $0.key) < ($1.bundleID, $1.key) })
    }

    public static func decode(_ data: Data) throws -> Set<ItemIdentity> {
        Set(try JSONDecoder().decode([ItemIdentity].self, from: data))
    }

    private struct LegacyIdentity: Codable {
        var bundleID: String
        var title: String
    }

    /// Reads version 1 (`{bundleID, title}`, keyed by window title) as legacy identities (`IdentityMigration.legacy`).
    public static func decodeLegacy(_ data: Data) throws -> Set<ItemIdentity> {
        Set(try JSONDecoder().decode([LegacyIdentity].self, from: data).map {
            IdentityMigration.legacy(bundleID: $0.bundleID, title: $0.title)
        })
    }
}
