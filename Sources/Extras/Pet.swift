import SwiftUI

/// A small bird that lives along the bottom of the screen.
@MainActor
final class Pet: ObservableObject {
    static let shared = Pet()
    enum Mood { case sit, hop, sleep }
    @Published private(set) var mood = Mood.sit
    @Published private(set) var left = false
    @Published private(set) var up = false
    private var panel: IslandPanel?
    private var next: Timer?
    static let size = NSSize(width: 64, height: 60)

    func update() {
        guard Prefs.pet else {
            next?.invalidate()
            next = nil
            panel?.orderOut(nil)
            panel = nil
            return
        }
        guard panel == nil, let s = NSScreen.screens.first else { return }
        let p = IslandPanel(
            contentRect: NSRect(origin: NSPoint(x: s.visibleFrame.midX, y: s.visibleFrame.minY), size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.contentView = FirstMouseHosting(rootView: BirdView(pet: self))
        p.orderFrontRegardless()
        panel = p
        later()
    }
    /// Wakes a few times a minute at most, so it costs next to nothing.
    private func later() {
        next?.invalidate()
        next = Timer.scheduledTimer(withTimeInterval: .random(in: 6...18), repeats: false) { _ in
            MainActor.assumeIsolated { Pet.shared.think() }
        }
        next?.tolerance = 2
    }
    private func think() {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if idle > 180 {
            mood = .sleep
            later()
            return
        }
        if Look.calm {
            mood = .sit
            left.toggle()
            later()
            return
        }
        hop(.random(in: 2...6))
        later()
    }
    func poke() {
        mood = .sit
        hop(3)
        later()
    }
    private func hop(_ n: Int) {
        guard n > 0, let p = panel, let s = (p.screen ?? NSScreen.screens.first)?.visibleFrame else {
            mood = .sit
            return
        }
        if mood != .hop {
            mood = .hop
            left = p.frame.midX > s.midX ? Int.random(in: 0..<3) > 0 : Int.random(in: 0..<3) == 0
        }
        if p.frame.minX < s.minX + 30 { left = false } else if p.frame.maxX > s.maxX - 30 { left = true }
        withAnimation(.easeOut(duration: 0.13)) { up = true }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.26
            c.timingFunction = CAMediaTimingFunction(name: .linear)
            p.animator().setFrame(
                NSRect(x: p.frame.minX + (left ? -26 : 26), y: s.minY, width: Self.size.width, height: Self.size.height), display: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in withAnimation(.easeIn(duration: 0.13)) { self?.up = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) { [weak self] in MainActor.assumeIsolated { self?.hop(n - 1) } }
    }
}

struct BirdView: View {
    @ObservedObject var pet: Pet
    private let coat = Color(red: 1, green: 0.27, blue: 0.23), wing = Color(red: 0.8, green: 0.17, blue: 0.15),
        beak = Color(red: 1, green: 0.72, blue: 0.2)
    var body: some View {
        ZStack(alignment: .bottom) {
            HStack(spacing: 7) { ForEach(0..<2, id: \.self) { _ in Capsule().fill(beak).frame(width: 2.5, height: 9) } }
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 10, y: 22))
                    p.addLine(to: CGPoint(x: -5, y: 14))
                    p.addLine(to: CGPoint(x: -4, y: 24))
                    p.addLine(to: CGPoint(x: 10, y: 32))
                    p.closeSubpath()
                }.fill(wing)
                Ellipse().fill(coat).frame(width: 40, height: 34)
                Ellipse().fill(Color.white.opacity(0.9)).frame(width: 22, height: 17).offset(x: 6, y: 8)
                Ellipse().fill(wing).frame(width: 21, height: 15).rotationEffect(.degrees(pet.up ? -28 : 14)).offset(
                    x: -9, y: pet.up ? -2 : 4)
                Path { p in
                    p.move(to: CGPoint(x: 38, y: 11))
                    p.addLine(to: CGPoint(x: 48, y: 15))
                    p.addLine(to: CGPoint(x: 38, y: 19))
                    p.closeSubpath()
                }.fill(beak)
                if pet.mood == .sleep {
                    Capsule().fill(.black).frame(width: 7, height: 1.8).offset(x: 9, y: -5)
                } else {
                    Circle().fill(.black).frame(width: 5.5, height: 5.5).overlay(
                        Circle().fill(.white).frame(width: 1.8, height: 1.8).offset(x: 1, y: -1)
                    ).offset(x: 9, y: -5)
                }
            }
            .frame(width: 40, height: 34).padding(.bottom, 6)
            .scaleEffect(y: pet.mood == .sleep ? 0.9 : 1, anchor: .bottom)
        }
        .scaleEffect(x: pet.left ? -1 : 1)
        .offset(y: pet.up ? -14 : 0)
        .frame(width: Pet.size.width, height: Pet.size.height, alignment: .bottom)
        .contentShape(Rectangle()).onTapGesture { pet.poke() }
        .contextMenu {
            Button("Send Away") {
                UserDefaults.standard.set(false, forKey: "pet")
                pet.update()
            }
        }
        .accessibilityLabel("Pet bird")
    }
}
