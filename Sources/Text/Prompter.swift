import SwiftUI

/// A script that scrolls right under the camera.
struct PrompterTab: View {
    @ObservedObject var island: Island
    @ObservedObject private var script = Hub.shared.script
    @AppStorage("promptSpeed") private var speed = 40.0
    @AppStorage("promptSize") private var size = 24.0
    @State private var start: Date?
    @State private var done = 0.0
    @State private var follow: Follower?
    @State private var tall: CGFloat = 0
    @ObservedObject private var voice = Voice.shared
    var body: some View {
        VStack(spacing: 8) {
            if start == nil && done == 0 && follow == nil {
                TextEditor(text: $script.value).font(.system(size: 14)).scrollContentBackground(.hidden).padding(10).background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card)
                ).accessibilityLabel("Script")
            } else {
                GeometryReader { _ in
                    TimelineView(.animation(paused: start == nil)) { c in
                        Text(script.value).font(.system(size: size, weight: .medium)).lineSpacing(6).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
                            .background(
                                GeometryReader { g in
                                    Color.clear.onAppear { tall = g.size.height }.onChange(of: g.size.height) { _, h in tall = h }
                                }
                            )
                            .offset(
                                y: follow.map { 60 - tall * $0.fraction } ?? 20 - done
                                    - (start.map { c.date.timeIntervalSince($0) * speed } ?? 0))
                    }
                }
                .clipped().mask(
                    LinearGradient(
                        stops: [.init(color: .white, location: 0), .init(color: .white, location: 0.7), .init(color: .clear, location: 1)],
                        startPoint: .top, endPoint: .bottom))
            }
            HStack(spacing: 10) {
                Round(start == nil ? "play.fill" : "pause.fill", start == nil ? "Start" : "Pause", side: 32) {
                    if let s = start {
                        done += Date().timeIntervalSince(s) * speed
                        start = nil
                        island.pinned = false
                    } else if !script.value.isEmpty {
                        start = Date()
                        island.pinned = true
                    }
                }
                Round(follow == nil ? "waveform" : "mic.fill", "Follow my voice", on: follow != nil, side: 32) {
                    if follow != nil {
                        voice.stop()
                        follow = nil
                    } else if !script.value.isEmpty {
                        start = nil
                        done = 0
                        follow = Follower(script.value)
                        island.pinned = true
                        voice.start({ s in withAnimation(.easeOut(duration: 0.5)) { follow?.hear(s) } }) { _ in }
                    }
                }
                if start != nil || done > 0 || follow != nil {
                    Pill("Back to Script") {
                        start = nil
                        done = 0
                        if follow != nil {
                            voice.stop()
                            follow = nil
                        }
                        island.pinned = false
                    }
                }
                Spacer()
                Text("Speed").font(.system(size: 12)).foregroundStyle(Look.dim)
                Track(value: (speed - 10) / 110) { v, _ in
                    if let s = start {
                        done += Date().timeIntervalSince(s) * speed
                        start = Date()
                    }
                    speed = 10 + v * 110
                }.frame(width: 110).accessibilityLabel("Speed")
                Text("Size").font(.system(size: 12)).foregroundStyle(Look.dim)
                Track(value: (size - 14) / 30) { v, _ in size = 14 + v * 30 }.frame(width: 90).accessibilityLabel("Text size")
            }
        }
    }
}
