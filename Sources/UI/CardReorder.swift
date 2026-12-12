// 自动化指令 · 卡片拖动排序
//
// 和「快捷指令」的行为保持一致：
// - 按住卡片拖动时，原卡片直接从卡位里被抬起来跟着光标走，源卡位留空；
// - 其他卡片不实时让位，保持原布局不动；
// - 两张卡之间出现蓝色插入线，标出松手后会插到哪里；
// - 松手后才用 `withAnimation` 更新顺序，卡片再动画到新位置。
//
// 全部用 SwiftUI 原生 `DragGesture` + `GeometryReader` + `PreferenceKey`
// 实现，不依赖 AppKit 拖拽会话。

import SwiftUI

enum CardReorderAxis {
    case grid
    case list
}

/// 蓝色插入线：`target` 是插到哪张卡前面（nil 表示末尾）。
struct CardInsertion {
    var target: String?
    var rect: CGRect
    var vertical: Bool
}

/// 卡片在重排容器里的布局 frame（拖动时除被拖卡片外都保持不动）。
private struct CardReorderFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

/// 可拖动排序的卡片区域：网格或列表。
struct CardReorderArea<Content: View>: View {
    let ids: [String]
    let axis: CardReorderAxis
    let cardWidth: CGFloat
    let spacing: CGFloat
    let onMove: (String, String?) -> Void
    private let content: (String) -> Content

    @State private var draggingID: String?
    @State private var dragOffset: CGSize = .zero
    @State private var insertion: CardInsertion?
    @State private var frames: [String: CGRect] = [:]

    init(ids: [String],
         axis: CardReorderAxis,
         cardWidth: CGFloat,
         spacing: CGFloat,
         onMove: @escaping (String, String?) -> Void,
         @ViewBuilder content: @escaping (String) -> Content) {
        self.ids = ids
        self.axis = axis
        self.cardWidth = cardWidth
        self.spacing = spacing
        self.onMove = onMove
        self.content = content
    }

    var body: some View {
        layout
            .coordinateSpace(name: "cardReorderSpace")
            .onPreferenceChange(CardReorderFrameKey.self) { frames = $0 }
            .overlay { insertionLine }
    }

    @ViewBuilder
    private var layout: some View {
        if axis == .grid {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: cardWidth, maximum: cardWidth),
                                   spacing: spacing)],
                alignment: .leading,
                spacing: spacing
            ) {
                cards
            }
        } else {
            LazyVStack(alignment: .leading, spacing: spacing) {
                cards
            }
        }
    }

    private var cards: some View {
        ForEach(ids, id: \.self) { id in
            content(id)
                .contentShape(Rectangle())
                .background { frameReader(id) }
                .offset(draggingID == id ? dragOffset : .zero)
                .zIndex(draggingID == id ? 1 : 0)
                .gesture(dragGesture(id))
        }
    }

    private func frameReader(_ id: String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: CardReorderFrameKey.self,
                value: [id: geo.frame(in: .named("cardReorderSpace"))]
            )
        }
    }

    private var insertionLine: some View {
        GeometryReader { geo in
            if let insertion {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: insertion.vertical ? 3 : geo.size.width,
                           height: insertion.vertical ? insertion.rect.height : 3)
                    .shadow(color: Color.accentColor.opacity(0.45), radius: 5)
                    .position(x: insertion.vertical ? insertion.rect.midX : geo.size.width / 2,
                              y: insertion.rect.midY)
            }
        }
        .allowsHitTesting(false)
    }

    private func dragGesture(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("cardReorderSpace"))
            .onChanged { value in
                if draggingID == nil { draggingID = id }
                guard draggingID == id else { return }
                dragOffset = value.translation
                insertion = computeInsertion(at: value.location, excluding: id)
            }
            .onEnded { value in
                guard draggingID == id else { return }
                // 拖出卡片区域松手视为取消，不改顺序。
                guard isInsideArea(value.location) else {
                    withAnimation(.easeOut(duration: 0.15)) {
                        draggingID = nil
                        dragOffset = .zero
                        insertion = nil
                    }
                    return
                }
                let result = computeInsertion(at: value.location, excluding: id)
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    onMove(id, result?.target)
                    draggingID = nil
                    dragOffset = .zero
                    insertion = nil
                }
            }
    }

    private func isInsideArea(_ point: CGPoint) -> Bool {
        let bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isNull else { return true }
        return bounds.insetBy(dx: -spacing, dy: -spacing).contains(point)
    }

    private func computeInsertion(at point: CGPoint, excluding id: String) -> CardInsertion? {
        let remaining = ids.filter { $0 != id }
        guard !remaining.isEmpty else { return nil }
        switch axis {
        case .grid:
            return gridInsertion(at: point, remaining: remaining)
        case .list:
            return listInsertion(at: point, remaining: remaining)
        }
    }

    private func gridInsertion(at point: CGPoint, remaining: [String]) -> CardInsertion? {
        let entries = remaining.compactMap { id -> (String, CGRect)? in
            frames[id].map { (id, $0) }
        }
        guard !entries.isEmpty else { return nil }

        let rows = Dictionary(grouping: entries) { Int(round($0.1.minY)) }
        guard let rowKey = rows.keys.min(by: {
            abs(point.y - rowCenter(rows[$0] ?? [])) < abs(point.y - rowCenter(rows[$1] ?? []))
        }), let row = rows[rowKey] else { return nil }

        let sortedRow = row.sorted { $0.1.minX < $1.1.minX }
        guard let first = sortedRow.first, let last = sortedRow.last else { return nil }

        var target: String?
        var lineX: CGFloat
        if point.x < first.1.midX {
            target = first.0
            lineX = first.1.minX - spacing / 2
        } else if point.x >= last.1.midX {
            lineX = last.1.maxX + spacing / 2
            if let nextKey = rows.keys.sorted().first(where: { $0 > rowKey }),
               let nextRow = rows[nextKey]?.sorted(by: { $0.1.minX < $1.1.minX }),
               let nextFirst = nextRow.first {
                target = nextFirst.0
            }
        } else {
            var index = 1
            while index < sortedRow.count, point.x >= sortedRow[index].1.midX {
                index += 1
            }
            target = sortedRow[index].0
            lineX = sortedRow[index].1.minX - spacing / 2
        }

        return CardInsertion(
            target: target,
            rect: CGRect(x: lineX - 1.5, y: first.1.minY, width: 3, height: first.1.height),
            vertical: true
        )
    }

    private func listInsertion(at point: CGPoint, remaining: [String]) -> CardInsertion? {
        let sorted = remaining.compactMap { id -> (String, CGRect)? in
            frames[id].map { (id, $0) }
        }.sorted { $0.1.minY < $1.1.minY }
        guard let first = sorted.first, let last = sorted.last else { return nil }

        var target: String?
        var lineY: CGFloat
        if point.y < first.1.midY {
            target = first.0
            lineY = max(0, first.1.minY - spacing / 2)
        } else if point.y >= last.1.midY {
            target = nil
            lineY = last.1.maxY + spacing / 2
        } else {
            var index = 1
            while index < sorted.count, point.y >= sorted[index].1.midY {
                index += 1
            }
            target = sorted[index].0
            lineY = (sorted[index - 1].1.maxY + sorted[index].1.minY) / 2
        }

        return CardInsertion(
            target: target,
            rect: CGRect(x: 0, y: lineY - 1.5, width: 0, height: 3),
            vertical: false
        )
    }

    private func rowCenter(_ row: [(String, CGRect)]) -> CGFloat {
        guard !row.isEmpty else { return 0 }
        let minY = row.map(\.1.minY).min() ?? 0
        let maxY = row.map(\.1.maxY).max() ?? 0
        return (minY + maxY) / 2
    }
}
