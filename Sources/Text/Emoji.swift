import CoreMediaIO
import SwiftUI

struct EmojiTab: View {
    @State private var q = ""
    @State private var copied: String?
    @AppStorage("recentEmoji") private var recent = ""
    var body: some View {
        let found = Emoji.find(q)
        VStack(spacing: 8) {
            Field(prompt: "Search emoji", text: $q) { if let f = found.first { pick(f.char) } }
            if found.isEmpty {
                Empty(symbol: "face.dashed", title: "No emoji called “\(q)”")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 14), spacing: 2) {
                        if q.isEmpty { ForEach(Array(recent.prefix(14).enumerated()), id: \.offset) { _, c in cell(String(c), "recent") } }
                        ForEach(found, id: \.name) { e in cell(e.char, e.name) }
                    }
                }
            }
            Text(copied.map { "\($0) copied" } ?? "Click to copy").font(.system(size: 12)).foregroundStyle(Look.dim)
        }
    }
    private func cell(_ c: String, _ n: String) -> some View {
        Button {
            pick(c)
        } label: {
            Text(c).font(.system(size: 23)).frame(width: 40, height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain).help(n).accessibilityLabel(n)
    }
    private func pick(_ c: String) {
        let b = NSPasteboard.general
        b.clearContents()
        b.setString(c, forType: .string)
        copied = c
        recent = String((c + recent.filter { String($0) != c }).prefix(14))
    }
}

/// Emoji and links.
enum Emoji {
    /// Every emoji macOS knows, with its official name.
    static let all: [(char: String, name: String)] = {
        let ranges: [ClosedRange<UInt32>] = [
            0x1F600...0x1F64F, 0x1F900...0x1F9FF, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF, 0x1FA70...0x1FAFF, 0x2600...0x27BF, 0x2B00...0x2BFF,
            0x2300...0x23FF,
        ]
        return ranges.flatMap { $0 }.compactMap { UnicodeScalar($0) }.filter {
            $0.properties.isEmoji && !$0.properties.isEmojiModifier && $0.properties.generalCategory != .unassigned
        }
        .compactMap { s in
            s.properties.name.map { (s.properties.isEmojiPresentation ? String(s) : String(s) + "\u{FE0F}", $0.lowercased()) }
        }
    }()
    static func find(_ q: String) -> [(char: String, name: String)] {
        let w = q.lowercased().split(separator: " ")
        return w.isEmpty ? all : all.filter { e in w.allSatisfy { e.name.contains($0) } }
    }
}
