import SwiftUI
import TensorBarCore

/// GPU cards in balanced rows: the column count follows the card count
/// (8 → 4 + 4, 6 → 3 + 3) and drops when the container gets narrow.
struct GPUCardGrid: View {
    let gpus: [GPUInfo]
    var selectedIndex: Int? = nil
    var highlightedIndexes: Set<Int> = []
    var isStale: Bool = false
    var minCardWidth: CGFloat = 225
    let onSelect: (GPUInfo) -> Void

    @State private var width: CGFloat = 0

    static func cardID(_ index: Int) -> String { "gpu-card-\(index)" }

    var body: some View {
        LazyVGrid(columns: columns, spacing: TBSpacing.md) {
            ForEach(gpus) { gpu in
                GPUCard(
                    gpu: gpu,
                    isSelected: selectedIndex == gpu.index,
                    isStale: isStale,
                    isHighlighted: highlightedIndexes.contains(gpu.index)
                ) {
                    onSelect(gpu)
                }
                .id(Self.cardID(gpu.index))
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var columns: [GridItem] {
        let count = GPUGridLayout.columnCount(
            itemCount: gpus.count,
            // Before the first layout pass the width is unknown; assume roomy.
            availableWidth: width > 0 ? Double(width) : 10_000,
            minItemWidth: Double(minCardWidth),
            spacing: Double(TBSpacing.md)
        )
        return Array(repeating: GridItem(.flexible(), spacing: TBSpacing.md, alignment: .top), count: count)
    }
}
