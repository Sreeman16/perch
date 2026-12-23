import ImageIO
import PDFKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers
import Vision

/// File work. Everything here runs off the main thread, writes new files and leaves the originals alone.
/// The one exception is `move`, which moves them.
enum FileActions {
    struct Source {
        let url: URL?, name: String
        init(_ u: URL) {
            url = FileManager.default.fileExists(atPath: u.path) ? u : nil
            name = u.lastPathComponent
        }
    }

    @discardableResult
    static func export(_ s: Source, to dir: URL) throws -> URL {
        guard let u = s.url else { throw ActionError("“\(s.name)” can’t be found. It may have been deleted, or its disk isn’t connected.") }
        let dest = uniqueURL(in: dir, name: u.lastPathComponent)
        try FileManager.default.copyItem(at: u, to: dest)
        return dest
    }
    static func move(_ s: Source, to dir: URL) throws -> URL {
        guard let u = s.url else { throw ActionError("“\(s.name)” can’t be found. It may have been deleted, or its disk isn’t connected.") }
        if u.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL { return u }
        let dest = uniqueURL(in: dir, name: u.lastPathComponent)
        try FileManager.default.moveItem(at: u, to: dest)
        return dest
    }

    static func safeName(_ s: String) -> String {
        let cleaned = s.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters)).joined(
            separator: " "
        )
        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(60))
    }

    static func zip(_ sources: [Source], into dir: URL, name: String) throws -> URL {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for s in sources { try export(s, to: staging) }
        let out = uniqueURL(in: dir, name: safeName(name) + ".zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--sequesterRsrc", staging.path, out.path]
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            try? FileManager.default.removeItem(at: out)
            throw ActionError("The ZIP file couldn’t be created.")
        }
        return out
    }

    static func pdf(_ sources: [Source], into dir: URL, name: String) throws -> URL {
        let doc = PDFDocument()
        for s in sources {
            guard let u = s.url else { throw ActionError("“\(s.name)” can’t be found.") }
            if let d = PDFDocument(url: u) {
                if d.isLocked { throw ActionError("“\(s.name)” is password protected.") }
                for i in 0..<d.pageCount { if let p = d.page(at: i)?.copy() as? PDFPage { doc.insert(p, at: doc.pageCount) } }
            } else if let img = NSImage(contentsOf: u), let page = PDFPage(image: img) {
                doc.insert(page, at: doc.pageCount)
            } else {
                throw ActionError("“\(s.name)” isn’t an image or a PDF.")
            }
        }
        let out = uniqueURL(in: dir, name: safeName(name) + ".pdf")
        guard doc.pageCount > 0, doc.write(to: out) else { throw ActionError("The PDF couldn’t be created.") }
        return out
    }

    enum Resize { case scale(CGFloat), longest(Int) }

    /// Reads an image upright, never larger than the original.
    static func load(_ u: URL, resize: Resize?) throws -> (CGImage, CFString?) {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw ActionError("“\(u.lastPathComponent)” couldn’t be read as an image.") }
        let full = max(w, h)
        var side = full
        switch resize {
        case .scale(let k): side = max(1, Int((CGFloat(full) * k).rounded()))
        case .longest(let n): side = min(full, n)
        case nil: break
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw ActionError("“\(u.lastPathComponent)” couldn’t be read as an image.")
        }
        return (img, CGImageSourceGetType(src))
    }

    static func write(_ image: CGImage, as type: UTType, to dir: URL, name: String) throws -> URL {
        let img = type == .jpeg ? flattened(image) : image
        let out = uniqueURL(in: dir, name: name + "." + (type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? "png"))
        guard let d = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else {
            throw ActionError("This Mac can’t write \(type.localizedDescription ?? "that format").")
        }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw ActionError("“\(out.lastPathComponent)” couldn’t be saved.") }
        return out
    }

    /// JPEG has no transparency: use white instead of black behind it.
    static func flattened(_ image: CGImage) -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard
            let c = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: own ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return image }
        let r = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(r)
        c.draw(image, in: r)
        return c.makeImage() ?? image
    }

    static func resize(_ s: Source, _ r: Resize, into dir: URL) throws -> URL {
        guard let u = s.url else { throw ActionError("“\(s.name)” can’t be found.") }
        let (img, t) = try load(u, resize: r)
        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        let type = t.flatMap { writable.contains($0 as String) ? UTType($0 as String) : nil } ?? .png
        return try write(
            img, as: type == .gif ? .png : type, to: dir, name: "\(u.deletingPathExtension().lastPathComponent) \(img.width)x\(img.height)")
    }

    static func convert(_ s: Source, to type: UTType, into dir: URL) throws -> URL {
        guard let u = s.url else { throw ActionError("“\(s.name)” can’t be found.") }
        return try write(load(u, resize: nil).0, as: type, to: dir, name: u.deletingPathExtension().lastPathComponent)
    }

    static func text(in sources: [Source]) throws -> String {
        var parts: [String] = []
        for s in sources {
            guard let u = s.url else { continue }
            if let t = PDFDocument(url: u)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                parts.append(t)
                continue
            }
            guard let (img, _) = try? load(u, resize: nil) else { continue }
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.automaticallyDetectsLanguage = true
            try VNImageRequestHandler(cgImage: img).perform([req])
            let t = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            if !t.isEmpty { parts.append(t) }
        }
        guard !parts.isEmpty else { throw ActionError("No text was found.") }
        return parts.joined(separator: "\n\n")
    }
}

extension FileActions {
    static let compressSizes: [(name: String, bytes: Int)] = [
        ("10 MB", 10_000_000), ("5 MB", 5_000_000), ("2 MB", 2_000_000), ("1 MB", 1_000_000), ("500 KB", 500_000),
    ]
    static func sizeName(_ bytes: Int) -> String {
        compressSizes.first { $0.bytes == bytes }?.name ?? ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func fileSize(_ u: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int ?? 0 }

    /// Makes one image or PDF fit under `limit`. Returns the same URL if it already does.
    /// A PDF keeps its real text, so it may stay above the limit; check the size of the result.
    static func compress(_ s: Source, under limit: Int, into dir: URL) throws -> URL {
        guard let u = s.url else { throw ActionError("“\(s.name)” can’t be found.") }
        let before = fileSize(u)
        if before <= limit { return u }

        if let doc = PDFDocument(url: u) {
            if doc.isLocked { throw ActionError("“\(s.name)” is password protected.") }
            return try compressPDF(u, doc, before, limit, dir)
        }

        if let src = CGImageSourceCreateWithURL(u as CFURL, nil), CGImageSourceGetCount(src) > 1,
            UTType(CGImageSourceGetType(src) as String? ?? "") == .gif
        {
            throw ActionError("“\(s.name)” is animated. Compressing it would remove the animation.")
        }
        let full = try load(u, resize: nil).0
        let clear = isTransparent(full)
        for k in [1, 0.85, 0.7, 0.55, 0.42, 0.32, 0.24, 0.16, 0.1] as [CGFloat] {
            let img = k == 1 ? full : try load(u, resize: .scale(k)).0
            let best = clear ? encode(img, .png, 1).flatMap { $0.count <= limit ? $0 : nil } : bestJPEG(img, limit)
            if let d = best {
                let out = uniqueURL(in: dir, name: u.deletingPathExtension().lastPathComponent + (clear ? ".png" : ".jpg"))
                try d.write(to: out)
                return out
            }
        }
        throw ActionError("“\(s.name)” can’t be made that small.")
    }

    /// Shrinks the pictures inside a PDF step by step. Text, links, notes and form fields must all survive, or the
    /// original is kept.
    private static func compressPDF(_ u: URL, _ doc: PDFDocument, _ before: Int, _ limit: Int, _ dir: URL) throws -> URL {
        func marks(_ d: PDFDocument) -> Int { (0..<d.pageCount).reduce(0) { $0 + (d.page(at: $1)?.annotations.count ?? 0) } }
        func letters(_ d: PDFDocument) -> Int { (d.string ?? "").filter { !$0.isWhitespace }.count }
        var best: URL?
        for (quality, side) in [(0.8, 2400), (0.7, 1800), (0.6, 1400), (0.5, 1100), (0.4, 900)] {
            let image: [String: Any] = [
                "Compression Quality": quality, "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": ["ImageScaleFactor": 0, "ImageScaleInterpolate": true, "ImageSizeMax": side, "ImageSizeMin": 0]
                    as [String: Any],
            ]
            guard
                let filter = QuartzFilter(properties: [
                    "Domains": ["Applications": true], "FilterType": 1, "Name": "Smaller images",
                    "FilterData": ["ColorSettings": ["ImageSettings": image]],
                ]),
                let fresh = PDFDocument(url: u)
            else { break }
            let out = uniqueURL(in: dir, name: u.lastPathComponent)
            let ok = fresh.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
            guard ok, let now = PDFDocument(url: out), now.pageCount == doc.pageCount, marks(now) == marks(doc),
                letters(now) == letters(doc),
                fileSize(out) < best.map(fileSize) ?? before
            else {
                try? FileManager.default.removeItem(at: out)
                continue
            }
            if let b = best { try? FileManager.default.removeItem(at: b) }
            best = out
            if fileSize(out) <= limit { break }
        }
        guard let b = best else { return u }
        let clean = dir.appendingPathComponent(u.lastPathComponent)
        if b != clean, !FileManager.default.fileExists(atPath: clean.path), (try? FileManager.default.moveItem(at: b, to: clean)) != nil {
            return clean
        }
        return b
    }

    /// The highest quality that fits. Below 0.5 a smaller picture looks better than a blocky one, so it gives up there.
    private static func bestJPEG(_ img: CGImage, _ limit: Int) -> Data? {
        let flat = flattened(img)
        guard var best = encode(flat, .jpeg, 0.5), best.count <= limit else { return nil }
        var lo: CGFloat = 0.5
        var hi: CGFloat = 0.92
        for _ in 0..<5 {
            let q = (lo + hi) / 2
            guard let d = encode(flat, .jpeg, q) else { break }
            if d.count <= limit {
                best = d
                lo = q
            } else {
                hi = q
            }
        }
        return best
    }

    private static func encode(_ img: CGImage, _ type: UTType, _ q: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }

    static func isTransparent(_ img: CGImage) -> Bool {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(img.alphaInfo) { return false }
        let k = min(1, 512 / CGFloat(max(img.width, img.height)))
        let w = max(1, Int(CGFloat(img.width) * k))
        let h = max(1, Int(CGFloat(img.height) * k))
        var a = [UInt8](repeating: 0, count: w * h)
        return a.withUnsafeMutableBytes { p in
            guard
                let c = CGContext(
                    data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return true }
            c.setBlendMode(.copy)
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return p.contains { $0 < 250 }
        }
    }

    /// Copies a photo without its location, camera and date details. The picture itself isn't re-compressed when the
    /// format allows that; otherwise it is saved again at high quality.
    static func removeDetails(_ s: Source, into dir: URL) throws -> URL {
        guard let u = s.url, let src = CGImageSourceCreateWithURL(u as CFURL, nil), let type = CGImageSourceGetType(src) else {
            throw ActionError("“\(s.name)” couldn’t be read as an image.")
        }
        let out = uniqueURL(in: dir, name: u.lastPathComponent)
        // Only which way up the picture goes is kept.
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let turn = props?[kCGImagePropertyOrientation] as? Int ?? 1
        let meta = CGImageMetadataCreateMutable()
        CGImageMetadataSetValueWithPath(meta, nil, "tiff:Orientation" as CFString, "\(turn)" as CFString)
        let options = [kCGImageDestinationMetadata: meta]
        func turnOf(_ u: URL) -> Int {
            CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[
                kCGImagePropertyOrientation] as? Int ?? 1
        }
        if let d = CGImageDestinationCreateWithURL(out as CFURL, type, CGImageSourceGetCount(src), nil),
            CGImageDestinationCopyImageSource(d, src, options as CFDictionary, nil), privateDetails(out).isEmpty, turnOf(out) == turn,
            fileSize(out) > 0
        {
            return out
        }
        try? FileManager.default.removeItem(at: out)
        let (img, t) = try load(u, resize: nil)
        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        let ty = t.flatMap { writable.contains($0 as String) ? UTType($0 as String) : nil } ?? .png
        let again = try write(img, as: ty, to: dir, name: u.deletingPathExtension().lastPathComponent)
        guard privateDetails(again).isEmpty else {
            try? FileManager.default.removeItem(at: again)
            throw ActionError("The private details in “\(s.name)” couldn’t be removed.")
        }
        return again
    }

    /// Names of the private details still inside an image; empty when it is clean.
    static func privateDetails(_ u: URL) -> [String] {
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
            let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else { return ["unreadable"] }
        var found: [String] = []
        if let g = p[kCGImagePropertyGPSDictionary] as? [CFString: Any], !g.isEmpty { found.append("location") }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if exif[kCGImagePropertyExifDateTimeOriginal] != nil || tiff[kCGImagePropertyTIFFDateTime] != nil { found.append("date") }
        if tiff[kCGImagePropertyTIFFModel] != nil || tiff[kCGImagePropertyTIFFMake] != nil || exif[kCGImagePropertyExifLensModel] != nil
            || exif[kCGImagePropertyExifBodySerialNumber] != nil
        {
            found.append("camera")
        }
        if tiff[kCGImagePropertyTIFFArtist] != nil || exif[kCGImagePropertyExifCameraOwnerName] != nil { found.append("owner") }
        return found
    }

    // MARK: renaming many files

    /// "Launch 1.jpg", "Launch 2.png", … in shelf order.
    static func numbered(_ urls: [URL], base: String) -> [(from: URL, to: URL)] {
        let clean = base.replacingOccurrences(of: "/", with: ":").trimmingCharacters(in: .whitespaces)
        return urls.enumerated().map { i, u in
            let n = "\(clean) \(i + 1)"
            return (u, u.deletingLastPathComponent().appendingPathComponent(u.pathExtension.isEmpty ? n : "\(n).\(u.pathExtension)"))
        }
    }

    /// Renames all of them or none. Goes through temporary names so files can swap names with each other.
    static func rename(_ moves: [(from: URL, to: URL)]) throws {
        let fm = FileManager.default
        let mine = Set(moves.map { $0.from.path.lowercased() })
        if let taken = moves.first(where: { fm.fileExists(atPath: $0.to.path) && !mine.contains($0.to.path.lowercased()) }) {
            throw ActionError("“\(taken.to.lastPathComponent)” already exists in the same folder. Nothing was renamed.")
        }
        var done: [(from: URL, to: URL)] = []
        do {
            let temps = moves.map { $0.from.deletingLastPathComponent().appendingPathComponent(".perch-\(UUID().uuidString)") }
            for (m, t) in Swift.zip(moves, temps) {
                try fm.moveItem(at: m.from, to: t)
                done.append((m.from, t))
            }
            for (m, t) in Swift.zip(moves, temps) {
                try fm.moveItem(at: t, to: m.to)
                done.append((t, m.to))
            }
        } catch {
            for d in done.reversed() { try? fm.moveItem(at: d.to, to: d.from) }
            throw ActionError("Nothing was renamed. \(error.localizedDescription)")
        }
    }
}

/// Everything that can be done with files in the notch. Results go to Pictures/Perch and into Files.
@MainActor
final class FileJobs: ObservableObject {
    static let shared = FileJobs()
    @Published private(set) var busy: String?
    private var tray: Tray { Hub.shared.tray }

    /// `replace` swaps each file here for its result. The original file itself always stays.
    func each(_ f: [URL], _ verb: String, _ work: @escaping @Sendable (FileActions.Source, URL) throws -> URL) {
        go(verb) { dir in
            try f.map { ($0, try work(.init($0), dir)) }
        } then: { (r: [(URL, URL)]) in
            for (a, b) in r where a != b { self.tray.swap(a, for: b) }
            self.say(
                r.contains { $0.0 != $0.1 } ? "checkmark.circle.fill" : "equal.circle.fill",
                r.contains { $0.0 != $0.1 } ? "Done" : "Already small enough", r.count == 1 ? r[0].1.lastPathComponent : "\(r.count) files")
        }
    }
    func one(_ verb: String, _ work: @escaping @Sendable (URL) throws -> URL) {
        go(verb, work) { u in
            self.tray.add([u])
            self.say("checkmark.circle.fill", "Done", u.lastPathComponent)
        }
    }
    private func say(_ s: String, _ t: String, _ d: String?, _ c: Color = .green) {
        if let i = Islands.shared.active, i.island.mode == .open {
            i.flash(t)
        } else {
            Islands.shared.show(Toast(symbol: s, title: t, detail: d, color: c, tab: .files), for: 3)
        }
    }
    private func go<T>(_ verb: String, _ work: @escaping @Sendable (URL) throws -> T, then: @escaping @MainActor (T) -> Void) {
        guard busy == nil else { return NSSound.beep() }
        busy = verb
        let dir = Capture.folder
        Task { @MainActor in
            let r: Result<T, Error> = await Task.detached { Result { try work(dir) } }.value
            busy = nil
            switch r {
            case .success(let v): then(v)
            case .failure(let e): showAlert("That didn’t work", e.localizedDescription)
            }
        }
    }
    func text(_ f: [URL]) {
        go("Reading") { _ in
            try FileActions.text(in: f.map(FileActions.Source.init))
        } then: { s in
            let b = NSPasteboard.general
            b.clearContents()
            b.setString(s, forType: .string)
            self.say("text.viewfinder", "Text copied", String(s.prefix(60)))
        }
    }
    func folder(_ f: [URL], move: Bool) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = move ? "Move Here" : "Copy Here"
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let to = p.url else { return }
        go(move ? "Moving" : "Copying") { _ in
            try f.map { ($0, move ? try FileActions.move(.init($0), to: to) : try FileActions.export(.init($0), to: to)) }
        } then: { (r: [(URL, URL)]) in
            if move { r.forEach { self.tray.swap($0.0, for: $0.1) } }
            self.say("folder.fill", move ? "Moved" : "Copied", to.lastPathComponent)
        }
    }
    func rename(_ f: [URL]) {
        let q = NSAlert()
        let t = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        t.stringValue = f[0].deletingPathExtension().lastPathComponent
        q.messageText = f.count == 1 ? "Rename" : "Rename \(f.count) files"
        q.informativeText =
            f.count == 1 ? "This renames the file itself." : "They’re numbered in this order. This renames the files themselves."
        q.accessoryView = t
        q.addButton(withTitle: "Rename")
        q.addButton(withTitle: "Cancel")
        q.window.initialFirstResponder = t
        NSApp.activate(ignoringOtherApps: true)
        guard q.runModal() == .alertFirstButtonReturn else { return }
        apply(f, t.stringValue)
    }
    func apply(_ f: [URL], _ name: String) {
        let n = name.replacingOccurrences(of: "/", with: ":").trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !n.hasPrefix(".") else { return NSSound.beep() }
        let moves =
            f.count == 1
            ? [
                (
                    from: f[0],
                    to: f[0].deletingLastPathComponent().appendingPathComponent(
                        f[0].pathExtension.isEmpty ? n : "\(n).\(f[0].pathExtension)")
                )
            ] : FileActions.numbered(f, base: n)
        do {
            try FileActions.rename(moves)
            moves.forEach { tray.swap($0.from, for: $0.to) }
        } catch { showAlert("That didn’t work", error.localizedDescription) }
    }
    func share(_ f: [URL]) {
        guard let v = NSApp.keyWindow?.contentView ?? Islands.shared.active?.panel.contentView else { return }
        NSSharingServicePicker(items: f).show(relativeTo: NSRect(x: v.bounds.midX, y: 10, width: 1, height: 1), of: v, preferredEdge: .minY)
    }
    func airDrop(_ f: [URL]) {
        if let s = NSSharingService(named: .sendViaAirDrop), s.canPerform(withItems: f) {
            NSApp.activate(ignoringOtherApps: true)
            s.perform(withItems: f)
        } else {
            NSSound.beep()
        }
    }

    private final class Looker: NSObject, QLPreviewPanelDataSource {
        var urls: [URL] = []
        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt i: Int) -> QLPreviewItem! { urls[i] as NSURL }
    }
    private let looker = Looker()
    func look(_ f: [URL]) {
        guard let p = QLPreviewPanel.shared() else { return }
        looker.urls = f
        NSApp.activate(ignoringOtherApps: true)
        p.dataSource = looker
        p.reloadData()
        p.makeKeyAndOrderFront(nil)
    }
}

/// The same menu for one file and for all of them.
struct FileMenu: View {
    let files: [URL]
    private var jobs: FileJobs { .shared }
    private func all(_ t: UTType...) -> Bool {
        !files.isEmpty
            && files.allSatisfy { f in UTType(filenameExtension: f.pathExtension).map { x in t.contains { x.conforms(to: $0) } } ?? false }
    }
    var body: some View {
        let f = files
        Button("Open") { f.forEach { NSWorkspace.shared.open($0) } }
        Button("Quick Look") { jobs.look(f) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(f) }
        Button("Share…") { jobs.share(f) }
        Divider()
        Button(f.count == 1 ? "Rename…" : "Rename All…") { jobs.rename(f) }
        Button("Copy to Folder…") { jobs.folder(f, move: false) }
        Button("Move to Folder…") { jobs.folder(f, move: true) }
        Button("Copy") {
            let b = NSPasteboard.general
            b.clearContents()
            b.writeObjects(f as [NSURL])
        }
        Button("Copy Path") {
            let b = NSPasteboard.general
            b.clearContents()
            b.setString(f.map(\.path).joined(separator: "\n"), forType: .string)
        }
        Divider()
        if all(.image) {
            Menu("Resize") {
                Button("Half Size") { jobs.each(f, "Resizing") { try FileActions.resize($0, .scale(0.5), into: $1) } }
                Button("Quarter Size") { jobs.each(f, "Resizing") { try FileActions.resize($0, .scale(0.25), into: $1) } }
                ForEach([2560, 1920, 1280, 640], id: \.self) { n in
                    Button("At Most \(String(n)) Pixels") { jobs.each(f, "Resizing") { try FileActions.resize($0, .longest(n), into: $1) } }
                }
            }
            Menu("Convert") {
                ForEach([("PNG", UTType.png), ("JPEG", .jpeg), ("HEIC", .heic), ("TIFF", .tiff)], id: \.0) { n, t in
                    Button(n) { jobs.each(f, "Converting") { try FileActions.convert($0, to: t, into: $1) } }
                }
            }
            Button("Remove Location and Camera Details") { jobs.each(f, "Cleaning") { try FileActions.removeDetails($0, into: $1) } }
        }
        if all(.image, .pdf) {
            Menu("Make Smaller") {
                ForEach(FileActions.compressSizes, id: \.bytes) { s in
                    Button("Under \(s.name)") { jobs.each(f, "Making smaller") { try FileActions.compress($0, under: s.bytes, into: $1) } }
                }
            }
            Button(f.count == 1 ? "Make PDF" : "Combine into PDF") {
                jobs.one("Making PDF") {
                    try FileActions.pdf(f.map(FileActions.Source.init), into: $0, name: f[0].deletingPathExtension().lastPathComponent)
                }
            }
            Button("Copy Text") { jobs.text(f) }
        }
        Button("Make ZIP") {
            jobs.one("Zipping") {
                try FileActions.zip(
                    f.map(FileActions.Source.init), into: $0, name: f.count == 1 ? f[0].deletingPathExtension().lastPathComponent : "Files")
            }
        }
    }
}

struct MoreMenu: View {
    let files: [URL]
    var body: some View {
        Menu {
            FileMenu(files: files)
        } label: {
            Text("More").font(.system(size: 12, weight: .semibold)).fixedSize()
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(.horizontal, 12).frame(height: 28).background(
            Capsule().fill(Look.raised))
    }
}
