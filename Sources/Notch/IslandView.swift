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
