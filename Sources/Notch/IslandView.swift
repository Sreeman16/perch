import SwiftUI

/// Black that grows out of the top edge. `ear` is the small outward curve at the screen edge.
struct NotchShape: Shape {
    var ear: CGFloat, radius: CGFloat, floating: Bool
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }
    func path(in r: CGRect) -> Path {
        if floating { return Path(roundedRect: r, cornerRadius: min(radius, r.height / 2), style: .continuous) }
        let k = min(radius, r.height - ear)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + ear, y: r.minY + ear), control: CGPoint(x: r.minX + ear, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + ear, y: r.maxY - k))
        p.addQuadCurve(to: CGPoint(x: r.minX + ear + k, y: r.maxY), control: CGPoint(x: r.minX + ear, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - ear - k, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - ear, y: r.maxY - k), control: CGPoint(x: r.maxX - ear, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - ear, y: r.minY + ear))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - ear, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Displays without a notch get a pill. Plain black disappears on a dark menu bar, so it has a lit edge, and a streak of light while nothing is going on.
struct PillLight: View {
    let resting: Bool
    var body: some View {
        ZStack {
            Capsule(style: .continuous).fill(
                LinearGradient(colors: [Color(white: 0.09), Color(white: 0.2)], startPoint: .top, endPoint: .bottom))
            Capsule(style: .continuous).strokeBorder(
                LinearGradient(colors: [Color(white: 0.42), Color(white: 0.62)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
            if resting {
                let light = LinearGradient(
                    colors: [
                        .clear, Color(red: 0.36, green: 0.62, blue: 1), .white, Color(red: 1, green: 0.8, blue: 0.68),
                        Color(red: 0.48, green: 0.44, blue: 1), .clear,
                    ], startPoint: .leading, endPoint: .trailing)
                Capsule().fill(light).frame(height: 7).blur(radius: 4).opacity(0.75).padding(.horizontal, 14)
                Capsule().fill(light).frame(height: 2).padding(.horizontal, 14)
            }
        }
        .accessibilityHidden(true)
    }
}

struct IslandView: View {
    @ObservedObject var island: Island
    @ObservedObject var media: Media
    @ObservedObject var timer: Countdown
    let act: (IslandController.Act) -> Void
    @AppStorage("invisible") private var invisible = false
    @AppStorage("glass") private var glass = false
    @AppStorage("mono") private var mono = false
    @AppStorage("rounded") private var rounded = false
    /// Nearly clear rather than gone, so pointing at it still works.
    private var hidden: Bool { invisible && island.mode == .closed && !media.playing && !timer.active }

    var body: some View {
        let size = island.size(island.mode, wing: island.wing(music: media.playing, timer: timer.active))
        let shape = NotchShape(
            ear: island.ear, radius: [.closed: 10, .peek: 22, .toast: 20, .open: 28, .snap: 24][island.mode]!, floating: !island.hasNotch)
        ZStack(alignment: .top) {
            // Glass only while open, and solid at the top so the camera stays hidden.
            if glass, island.mode == .open {
                Glass()
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0), .init(color: .black, location: 0.12),
                        .init(color: .black.opacity(0.74), location: 0.3), .init(color: .black.opacity(0.74), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            } else {
                shape.fill(.black)
            }
            if !island.hasNotch, island.mode == .closed { PillLight(resting: size.width <= island.notch.width) }
            Group {
                switch island.mode {
                case .closed: Wings(island: island, media: media, timer: timer)
                case .peek: Peek(island: island, media: media, timer: timer, act: act)
                case .toast: ToastView(island: island)
                case .snap: SnapView(island: island)
                case .open: OpenPanel(island: island, media: media, timer: timer, act: act)
                }
            }
            .padding(.horizontal, island.ear)
            .transition(.opacity.animation(.easeOut(duration: 0.14)))
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture {
            if island.mode == .open || island.mode == .toast && island.toast?.long != nil { return }
            if island.mode == .toast, let c = island.toast?.tap {
                act(.close)
                c.run()
            } else if island.mode == .toast, let l = island.toast?.link {
                act(.close)
                NSWorkspace.shared.open(l)
            } else {
                act(.open(island.mode == .toast ? island.toast?.tab : nil))
            }
        }
        .opacity(hidden ? 0.011 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.white).fontDesign(rounded ? .rounded : nil).saturation(mono ? 0 : 1)
        .animation(Look.move, value: size.width)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(appName)
    }
}
