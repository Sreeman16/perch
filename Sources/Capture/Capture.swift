import CoreWLAN
import SwiftUI
import Vision

/// Screenshots, recordings, text and codes from the screen, and colours.
@MainActor
final class Capture: ObservableObject {
    static let shared = Capture()
    @Published private(set) var recording: Date?
    private var recorder: Process?
    private var file: URL?

    static var folder: URL {
        let u = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent(appName)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private static func name(_ kind: String, _ ext: String) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return folder.appendingPathComponent("\(kind) \(f.string(from: Date())).\(ext)")
    }
    private func allowed() -> Bool {
        if Access.screen { return true }
        Islands.shared.show(
            Toast(
                symbol: "hand.raised.fill", title: "Allow Screen Recording", detail: "Then reopen \(appName) and try again", color: .orange),
            for: 6)
        Access.askScreen()
        return false
    }

    /// The panel closes first so it isn't in the picture.
    private func grab(_ args: [String], to u: URL) async -> Bool {
        Islands.shared.all.forEach { $0.close(animated: true) }
        try? await Task.sleep(nanoseconds: 450_000_000)
        await Shell.run("/usr/sbin/screencapture", args + [u.path])
        return FileManager.default.fileExists(atPath: u.path)  // absent when cancelled
    }

    func screenshot(whole: Bool = false) {
        guard allowed() else { return }
        Task { @MainActor in
            let u = Self.name("Screenshot", "png")
            guard await grab(whole ? ["-x"] : ["-i", "-x"], to: u) else { return }
            Hub.shared.tray.add([u])
            if let i = NSImage(contentsOf: u) {
                let b = NSPasteboard.general
                b.clearContents()
                b.writeObjects([i])
            }
            Islands.shared.show(
                Toast(symbol: "camera.viewfinder", title: "Screenshot copied", detail: "Also in Files and Pictures", tab: .files), for: 3)
            if Prefs.markUp { Markup.open(u) }
        }
    }
    /// For pictures made here rather than by macOS.
    func keep(_ i: CGImage, _ kind: String = "Long Screenshot", _ said: String = "Long screenshot copied") {
        let u = Self.name(kind, "png")
        let r = NSBitmapImageRep(cgImage: i)
        guard let d = r.representation(using: .png, properties: [:]), (try? d.write(to: u)) != nil else {
            return showAlert("The picture couldn’t be saved", "Check that there is room on the disk.")
        }
        Hub.shared.tray.add([u])
        let b = NSPasteboard.general
        b.clearContents()
        b.setData(d, forType: .png)
        Islands.shared.show(
            Toast(symbol: "camera.viewfinder", title: said, detail: "\(i.width) by \(i.height), also in Files", tab: .files), for: 4)
        if Prefs.markUp { Markup.open(u) }
    }
    func text() { read("Text copied", "text.viewfinder", "No text found") { Reader.text(in: $0) } }
    func code() { read("Code copied", "qrcode.viewfinder", "No code found") { Reader.codes(in: $0).joined(separator: "\n") } }

    private func read(_ done: String, _ symbol: String, _ none: String, _ f: @escaping @Sendable (CGImage) -> String) {
        guard allowed() else { return }
        Task { @MainActor in
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("perch-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: u) }
            guard await grab(["-i", "-x"], to: u), let cg = NSImage(contentsOf: u)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return }
            let s = await Task.detached { f(cg) }.value
            guard !s.isEmpty else { return Islands.shared.show(Toast(symbol: symbol, title: none)) }
            let b = NSPasteboard.general
            b.clearContents()
            b.setString(s, forType: .string)
            Islands.shared.show(Toast(symbol: symbol, title: done, detail: s.replacingOccurrences(of: "\n", with: " ")), for: 3)
        }
    }

    func record() {
        if let p = recorder {
            p.interrupt()
            return
        }  // finishes the file properly
        guard allowed() else { return }
        let u = Self.name("Recording", "mov")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-v", "-x", u.path]
        let n = NSScreen.screens.firstIndex { $0.frame.contains(NSEvent.mouseLocation) } ?? 0
        p.arguments?.insert("-D\(n + 1)", at: 2)
        p.standardInput = Pipe()
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.finished(u) } } }
        guard (try? p.run()) != nil else { return NSSound.beep() }
        recorder = p
        recording = Date()
        Islands.shared.active?.close(animated: true)
    }
    private func finished(_ u: URL) {
        recorder = nil
        recording = nil
        guard FileManager.default.fileExists(atPath: u.path) else { return }
        Hub.shared.tray.add([u])
        Islands.shared.show(
            Toast(symbol: "record.circle", title: "Recording saved", detail: u.lastPathComponent, color: Look.accent, tab: .files), for: 4)
    }

    func color() {
        Islands.shared.active?.close(animated: true)
        NSColorSampler().show { c in
            guard let s = c?.usingColorSpace(.sRGB) else { return }
            MainActor.assumeIsolated {
                let hex = Self.hex(s)
                let b = NSPasteboard.general
                b.clearContents()
                b.setString(hex, forType: .string)
                Hub.shared.colors.value = Array(([hex] + Hub.shared.colors.value.filter { $0 != hex }).prefix(12))
                Islands.shared.show(Toast(symbol: "eyedropper.halffull", title: hex, detail: "Copied", color: Color(nsColor: s)), for: 3)
            }
        }
    }
    nonisolated static func hex(_ c: NSColor) -> String {
        String(
            format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()),
            Int((c.blueComponent * 255).rounded()))
    }
}

enum Reader {
    static func text(in i: CGImage) -> String {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = true
        r.automaticallyDetectsLanguage = true
        try? VNImageRequestHandler(cgImage: i).perform([r])
        return (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
    static func codes(in i: CGImage) -> [String] {
        let r = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: i).perform([r])
        return (r.results ?? []).compactMap(\.payloadStringValue)
    }
}
