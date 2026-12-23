import AVFoundation
import Speech
import SwiftUI

/// Turns speech into text on this Mac. It refuses to use Apple's servers.
@MainActor
final class Voice: ObservableObject {
    static let shared = Voice()
    @Published private(set) var listening = false { didSet { Escape.refresh() } }
    private var typing = false
    var dictating: Bool { listening && typing }
    @Published private(set) var heard = ""
    private var engine: AVAudioEngine?, request: SFSpeechAudioBufferRecognitionRequest?, task: SFSpeechRecognitionTask?
    private var each: ((String) -> Void)?, stopping = false, finish: ((String) -> Void)?

    static func allow(_ done: @escaping @MainActor (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { s in
            AVCaptureDevice.requestAccess(for: .audio) { m in
                DispatchQueue.main.async { MainActor.assumeIsolated { done(s == .authorized && m) } }
            }
        }
    }
    func start(typing: Bool = false, _ each: @escaping (String) -> Void, _ finish: @escaping (String) -> Void) {
        guard !listening else { return }
        Self.allow { [weak self] ok in
            guard let self, !self.listening else { return }
            guard ok else {
                Islands.shared.show(
                    Toast(
                        symbol: "mic.slash.fill", title: "Allow Microphone and Speech", detail: "In System Settings, under Privacy",
                        color: .orange), for: 5)
                return Access.open("Microphone")
            }
            guard let r = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")), r.isAvailable,
                r.supportsOnDeviceRecognition
            else {
                return Islands.shared.show(
                    Toast(
                        symbol: "mic.slash.fill", title: "Speech isn’t ready",
                        detail: "Turn on Dictation in Keyboard settings to download it", color: .orange), for: 6)
            }
            let q = SFSpeechAudioBufferRecognitionRequest()
            q.requiresOnDeviceRecognition = true
            q.shouldReportPartialResults = true
            q.addsPunctuation = true
            let e = AVAudioEngine()
            let f = e.inputNode.outputFormat(forBus: 0)
            guard f.sampleRate > 0 else { return NSSound.beep() }
            e.inputNode.installTap(onBus: 0, bufferSize: 2048, format: f) { b, _ in q.append(b) }
            guard (try? e.start()) != nil else { return NSSound.beep() }
            self.engine = e
            self.request = q
            self.each = each
            self.finish = finish
            self.heard = ""
            self.stopping = false
            self.typing = typing
            self.listening = true
            self.task = r.recognitionTask(with: q) { x, err in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.request === q else { return }
                        if let x {
                            self.heard = x.bestTranscription.formattedString
                            self.each?(self.heard)
                        }
                        if x?.isFinal == true || err != nil { self.end() }
                    }
                }
            }
        }
    }
    /// Stops without typing anything.
    func cancel() {
        guard listening else { return }
        let f = finish
        finish = nil
        heard = ""
        end()
        f?("")
    }
    func stop() {
        guard listening, !stopping else { return }
        stopping = true
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        let q = request
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { if let self, self.request === q, q != nil { self.end() } }
        }
    }
    private func end() {
        if !stopping {
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
        }
        task?.cancel()
        task = nil
        request = nil
        engine = nil
        listening = false
        each = nil
        typing = false
        let f = finish
        finish = nil
        f?(heard)
    }

    /// Speak, and it types into the app in front.
    func dictate() {
        if listening { return stop() }
        Islands.shared.all.forEach { $0.close(animated: true) }
        func toast(_ s: String) -> Toast {
            var t = Toast(
                symbol: "mic.fill", title: "Listening", detail: s.isEmpty ? "Start talking" : String(s.suffix(46)), color: Look.accent)
            t.choices = [Choice(title: "Done") { Voice.shared.stop() }]
            return t
        }
        start(typing: true, { Islands.shared.show(toast($0), for: 60) }) { s in
            Islands.shared.all.forEach { $0.hideToast() }
            guard !s.isEmpty else { return }
            if Access.accessibility {
                Keys.paste(s)
            } else {
                let b = NSPasteboard.general
                b.clearContents()
                b.setString(s, forType: .string)
                Islands.shared.show(
                    Toast(symbol: "text.quote", title: "Copied what you said", detail: "Allow Accessibility to type it for you"), for: 4)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if Voice.shared.listening, Voice.shared.heard.isEmpty { Islands.shared.show(toast(""), for: 60) }
        }
    }
}

/// Finds where in a script someone is, from what was just heard. Tolerates missed words and never jumps far.
struct Follower {
    let words: [String]
    private(set) var at = 0
    init(_ s: String) { words = Self.split(s) }
    static func split(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "'’"))).map {
            $0.replacingOccurrences(of: "’", with: "'")
        }.filter { !$0.isEmpty }
    }
    mutating func hear(_ s: String) {
        let h = Array(Self.split(s).suffix(5))
        guard h.count >= 2, !words.isEmpty else { return }
        var best = (score: 0, end: at)
        for end in max(1, at - 3)...min(words.count, at + 30) where end >= 1 {
            let from = max(0, end - h.count - 1)
            let w = words[from..<end]
            guard w.last == h.last else { continue }
            let n = h.filter(w.contains).count
            if n > best.score { best = (n, end) }
        }
        if best.score >= min(3, h.count) { at = max(at, best.end) }
    }
    var fraction: Double { words.isEmpty ? 0 : Double(at) / Double(words.count) }
}
