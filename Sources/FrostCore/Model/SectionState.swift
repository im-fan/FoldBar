/// 物理上保留两道分隔项。折栏只提供抽屉和临时全部展开两种展示。
public enum SectionState: Sendable {
    case collapsed
    case expandedAll
}
