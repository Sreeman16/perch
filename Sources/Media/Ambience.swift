import AVFoundation
import CoreMediaIO
import SwiftUI

@MainActor
final class Ambience: ObservableObject {
    enum Kind: String, CaseIterable {
        case rain, waves, brown
        var label: String { ["rain": "Rain", "waves": "Waves", "brown": "Low hum"][rawValue]! }
    }
    @Published private(set) var playing: Kind?
    private var engine: AVAudioEngine?
    func toggle(_ k: Kind) {
        let was = playing
        engine?.stop()
        engine = nil
        playing = nil
        guard was != k else { return }
        let e = AVAudioEngine()
        let f = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        var low = 0.0
        var slow = 0.0
        var t = 0.0
        let n = AVAudioSourceNode(format: f) { _, _, count, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            guard let p = b[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            for i in 0..<Int(count) {
                let w = Double.random(in: -1...1)
                t += 1 / 44100
                low += (w - low) * 0.02
                slow += (w - slow) * 0.25
                switch k {
                case .brown: p[i] = Float(low * 1.6)
                case .rain: p[i] = Float((w - slow) * 0.10 + low * 0.35)
                case .waves:
                    let s = 0.5 + 0.5 * sin(2 * .pi * t / 9)
                    p[i] = Float((low * 1.1 + (w - slow) * 0.05) * (0.15 + 0.85 * s * s))
                }
            }
            return noErr
        }
        e.attach(n)
        e.connect(n, to: e.mainMixerNode, format: f)
        e.mainMixerNode.outputVolume = 0.6
        do {
            try e.start()
            engine = e
            playing = k
        } catch { NSSound.beep() }
    }
}
