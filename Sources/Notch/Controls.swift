import SwiftUI

/// One of a few choices; the chosen one is white.
struct OptionPill: View {
    let text: String, on: Bool, action: () -> Void
    init(_ t: String, on: Bool, action: @escaping () -> Void) {
        text = t
        self.on = on
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 12, weight: .semibold)).fixedSize().foregroundStyle(on ? .black : .white).padding(.horizontal, 12)
                .frame(height: 28).background(Capsule().fill(on ? .white : Look.card)).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct Field: View {
    let prompt: String
    @Binding var text: String
    var submit: () -> Void = {}
    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Look.dim)).textFieldStyle(.plain).font(.system(size: 13.5))
            .onSubmit(submit)
            .padding(.horizontal, 12).frame(height: 34).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card))
            .accessibilityLabel(prompt)
    }
}

/// What a page says when there is nothing in it yet.
struct Empty: View {
    let symbol: String, title: String
    var detail: String?
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 26, weight: .medium)).foregroundStyle(Look.dim)
            Text(title).font(.system(size: 13, weight: .semibold))
            if let detail {
                Text(detail).font(.system(size: 12)).foregroundStyle(Look.dim).multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            if let button { Pill(button, action: action).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Row<C: View>: View {
    var action: (() -> Void)?
    var height: CGFloat = 36
    @ViewBuilder var content: C
    @State private var over = false
    var body: some View {
        HStack(spacing: 10) { content }.font(.system(size: 13)).padding(.horizontal, 12).frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(over && action != nil ? Look.raised : Look.card))
            .contentShape(Rectangle())
            .onHover { over = $0 }.onTapGesture { action?() }
            .accessibilityElement(children: .combine).accessibilityAddTraits(action != nil ? .isButton : [])
    }
}

struct Rows<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        ScrollView(showsIndicators: false) { LazyVStack(spacing: 5) { content } }.clipShape(
            RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
}

struct Round: View {
    let symbol: String, label: String, on: Bool, side: CGFloat, action: () -> Void
    @State private var over = false
    init(_ symbol: String, _ label: String, on: Bool = false, side: CGFloat = 28, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.on = on
        self.side = side
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: side * 0.43, weight: .semibold))
                .foregroundStyle(on ? .black : .white)
                .frame(width: side, height: side)
                .background(Circle().fill(on ? .white : over ? Look.raised : Look.card))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Pill: View {
    let text: String, pad: CGFloat, action: () -> Void
    @State private var over = false
    init(_ t: String, pad: CGFloat = 12, action: @escaping () -> Void) {
        text = t
        self.pad = pad
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 12, weight: .semibold)).fixedSize().padding(.horizontal, pad).frame(height: 28)
                .background(Capsule().fill(over ? Color(white: 0.26) : Look.raised)).contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { over = $0 }
    }
}

struct Transport: View {
    @ObservedObject var media: Media
    var size: CGFloat
    var body: some View {
        HStack(spacing: size * 0.9) {
            key("backward.fill", "Previous", size) { media.send(.back) }
            key(media.playing ? "pause.fill" : "play.fill", media.playing ? "Pause" : "Play", size * 1.45) { media.send(.toggle) }
            key("forward.fill", "Next", size) { media.send(.next) }
        }
    }
    private func key(_ s: String, _ l: String, _ z: CGFloat, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Image(systemName: s).font(.system(size: z)).frame(width: size * 1.6, height: size * 1.9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(l).accessibilityLabel(l)
    }
}

struct Card<C: View>: View {
    var alignment: Alignment = .topLeading
    @ViewBuilder var content: C
    var body: some View {
        content.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Look.card))
    }
}

/// A thin slider you can click or drag.
struct Track: View {
    var value: Double, color: Color = .white
    var change: (Double, Bool) -> Void
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Look.raised)
                Capsule().fill(color).frame(width: g.size.width * min(max(value, 0), 1))
            }
            .frame(height: 5).frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { change(min(max($0.location.x / g.size.width, 0), 1), false) }.onEnded {
                    change(min(max($0.location.x / g.size.width, 0), 1), true)
                })
        }
        .frame(height: 16)
        .accessibilityElement().accessibilityValue("\(Int(value * 100)) percent")
        .accessibilityAdjustableAction { change(min(max(value + ($0 == .increment ? 0.05 : -0.05), 0), 1), true) }
    }
}
