import SwiftUI
import UniformTypeIdentifiers

func uniqueURL(in dir: URL, name: String) -> URL {
    let base = (name as NSString).deletingPathExtension
    let ext = (name as NSString).pathExtension
    var u = dir.appendingPathComponent(name)
    var n = 2
    while FileManager.default.fileExists(atPath: u.path) {
        u = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
        n += 1
    }
    return u
}

/// Turns anything dragged or pasted into files: links become .webloc, text becomes .txt, pictures become .png.
@MainActor
enum Intake {
    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL, .URL, .png, .tiff, .string] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }
    static var folder: URL {
        let u = Files.dir.appendingPathComponent("Dropped")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func canRead(_ p: NSPasteboard) -> Bool { p.availableType(from: types) != nil }

    /// Returns what is ready now. Files another app still has to write, such as mail attachments, arrive through `later`.
    static func read(_ p: NSPasteboard, later: @escaping @MainActor ([URL]) -> Void) -> [URL] {
        if let u = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { return u }
        if let r = p.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !r.isEmpty {
            let box = folder.appendingPathComponent(UUID().uuidString)
            try? FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
            for x in r {
                x.receivePromisedFiles(atDestination: box, options: [:], operationQueue: .main) { u, e in
                    MainActor.assumeIsolated { if e == nil { later([u]) } else { NSSound.beep() } }
                }
            }
            return []
        }
        func save(_ n: String, _ d: Data?) -> [URL] {
            let u = uniqueURL(in: folder, name: n)
            guard let d, (try? d.write(to: u)) != nil else { return [] }
            return [u]
        }
        if let s = p.string(forType: .URL)
            ?? p.string(forType: .string).flatMap({ $0.hasPrefix("https://") && !$0.contains(where: \.isWhitespace) ? $0 : nil }),
            let u = URL(string: s), ["http", "https"].contains(u.scheme ?? "")
        {
            let t = p.string(forType: .init("public.url-name")) ?? u.host ?? "Link"
            return save(
                FileActions.safeName(t) + ".webloc",
                try? PropertyListSerialization.data(fromPropertyList: ["URL": s], format: .xml, options: 0))
        }
        if let s = p.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return save(FileActions.safeName(String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))) + ".txt", Data(s.utf8))
        }
        if let d = p.data(forType: .png) { return save("Picture.png", d) }
        if let d = p.data(forType: .tiff) {
            return save("Picture.png", NSBitmapImageRep(data: d)?.representation(using: .png, properties: [:]))
        }
        return []
    }
    /// Removes files made here that are no longer in Files. Only ever looks inside its own folder.
    static func sweep(keeping k: [URL]) {
        let keep = Set(k.map { $0.resolvingSymlinksInPath().path })
        let fm = FileManager.default
        for u in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let p = u.resolvingSymlinksInPath().path
            if !keep.contains(where: { $0 == p || $0.hasPrefix(p + "/") }) { try? fm.removeItem(at: u) }
        }
    }
}
