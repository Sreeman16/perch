import SwiftUI

/// Whatever any app is playing. A small helper asks macOS and streams changes; no permission is involved.
@MainActor
final class Media: ObservableObject {
    struct Track: Equatable {
        var title: String, artist = "", album = ""
        var duration: Double = 0
        var playing = false
        var app = ""
        var pid: Int32 = 0
        var key: String { "\(title)|\(artist)|\(album)" }
    }
    @Published private(set) var track: Track?
    @Published private(set) var art: NSImage?
    @Published private(set) var tint: Color = .white
    @Published private(set) var broken = false
    var onTrack: (Track?) -> Void = { _ in }
    private var position: Double = 0
    private var stamp = Date()
    private var helper: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var tries = 0

    var playing: Bool { track?.playing == true }
    func elapsed(at now: Date) -> Double {
        guard let t = track else { return 0 }
        let p = position + (t.playing ? now.timeIntervalSince(stamp) : 0)
        return t.duration > 0 ? min(max(p, 0), t.duration) : max(p, 0)
    }

    func start() {
        guard let lib = Bundle.main.url(forResource: "nowplaying", withExtension: "dylib"),
            let pl = Bundle.main.url(forResource: "nowplaying", withExtension: "pl")
        else {
            broken = true
            return
        }
        let p = Process()
        let out = Pipe()
        let inp = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [pl.path, lib.path]
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(d) } }
        }
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended() } } }
        do { try p.run() } catch {
            broken = true
            return
        }
        helper = p
        input = inp.fileHandleForWriting
    }
    /// The title macOS gives when asked from scratch: empty when nothing is playing, nil when it doesn’t answer.
    static func askAgain() async -> String? {
        guard let lib = Bundle.main.url(forResource: "nowplaying", withExtension: "dylib"),
            let pl = Bundle.main.url(forResource: "nowplaying", withExtension: "pl")
        else { return nil }
        // The helper stops when its input closes, which is after two seconds here.
        let r = await Shell.run("/bin/sh", ["-c", "sleep 2 | /usr/bin/perl \"$0\" \"$1\"", pl.path, lib.path])
        guard let line = r.out.split(separator: "\n").last,
            let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], j["error"] == nil
        else { return nil }
        return j["title"] as? String ?? ""
    }
    func stop() {
        helper?.terminationHandler = nil
        try? input?.close()
        input = nil
    }
    private func ended() {
        clear()
        input = nil
        tries += 1
        guard tries < 6 else {
            broken = true
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(tries) * 3) { MainActor.assumeIsolated { self.start() } }
    }
    private func receive(_ d: Data) {
        buffer.append(d)
        while let n = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<n]
            if let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { heard(j) }
            buffer = Data(buffer[buffer.index(after: n)...])
        }
    }

    func heard(_ j: [String: Any]) {
        guard j["error"] == nil, let title = j["title"] as? String, !title.isEmpty else {
            if track != nil { clear() }
            return
        }
        tries = 0
        let pid = (j["pid"] as? NSNumber)?.int32Value ?? 0
        var t = Track(
            title: title, artist: j["artist"] as? String ?? "", album: j["album"] as? String ?? "",
            duration: (j["duration"] as? NSNumber)?.doubleValue ?? 0)
        t.playing = (j["playing"] as? NSNumber)?.boolValue ?? false
        t.pid = pid
        t.app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? ""
        let new = t.key != track?.key
        if new {
            art = nil
            tint = .white
        }
        position = (j["elapsedtime"] as? NSNumber)?.doubleValue ?? 0
        stamp = (j["timestamp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date()
        if t != track { track = t } else { objectWillChange.send() }
        if let s = j["art"] as? String, let d = Data(base64Encoded: s), let i = NSImage(data: d) { setArt(i) }
        if new { onTrack(t) }
    }
    private func clear() {
        track = nil
        art = nil
        tint = .white
        position = 0
        onTrack(nil)
    }
    func setArt(_ i: NSImage) {
        art = i
        tint = Self.tint(of: i)
    }

    /// The cover's average colour, brightened enough to read on black.
    static func tint(of i: NSImage) -> Color {
        guard let cg = i.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
        var px = [UInt8](repeating: 0, count: 4)
        px.withUnsafeMutableBytes { b in
            let c = CGContext(
                data: b.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.interpolationQuality = .medium
            c?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let n = NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        return Color(
            nsColor: NSColor(
                colorSpace: .sRGB, hue: n.hueComponent,
                saturation: n.saturationComponent < 0.12 ? 0 : min(n.saturationComponent * 1.2, 0.75), brightness: 0.95, alpha: 1))
    }

    enum Command: Int { case toggle = 2, next = 4, back = 5 }
    func send(_ c: Command) { write("cmd \(c.rawValue)\n") }
    func seek(_ s: Double) {
        position = s
        stamp = Date()
        objectWillChange.send()
        write("seek \(s)\n")
    }
    private func write(_ s: String) {
        guard let i = input else { return NSSound.beep() }
        try? i.write(contentsOf: Data(s.utf8))
    }
    func openApp() { if let p = track?.pid { NSRunningApplication(processIdentifier: p)?.activate() } }
}
