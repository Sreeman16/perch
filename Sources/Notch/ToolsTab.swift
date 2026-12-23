import SwiftUI

struct ToolsTab: View {
    let act: (IslandController.Act) -> Void
    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 8), spacing: 8) {
                ForEach(Tab.more, id: \.self) { t in Tile(symbol: t.symbol, label: t.label, height: 57) { act(.tab(t)) } }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct Tile: View {
    let symbol: String, label: String
    var on = false, height: CGFloat = 84
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: height > 70 ? 20 : 15, weight: .medium)).frame(height: height > 70 ? 24 : 18)
                Text(label).font(.system(size: 11.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
            }
            .foregroundStyle(on ? .black : .white).padding(.horizontal, 4)
            .frame(maxWidth: .infinity).frame(height: height)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? .white : over ? Look.raised : Look.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { over = $0 }.accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}
