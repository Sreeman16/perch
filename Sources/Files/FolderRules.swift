import SwiftUI
import UniformTypeIdentifiers

/// Folders that fill Files by themselves.
struct FolderRule: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case everything = "Everything", screenshots = "Screenshots", images = "Images", pdfs = "PDFs", documents = "Documents", media =
            "Audio and video", archives = "Archives"
    }
    var id = UUID()
    var path: String
    var kind = Kind.everything
    func matches(_ u: URL) -> Bool {
        guard u.deletingLastPathComponent().standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path else {
            return false
        }
        if kind == .everything { return true }
        if kind == .screenshots { return getxattr(u.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 }  // macOS marks its own
        guard let t = (try? u.resourceValues(forKeys: [.contentTypeKey]))?.contentType else { return false }
        switch kind {
        case .images: return t.conforms(to: .image)
        case .pdfs: return t.conforms(to: .pdf)
        case .documents: return [UTType.text, .pdf, .presentation, .spreadsheet, .compositeContent].contains { t.conforms(to: $0) }
        case .media: return t.conforms(to: .audiovisualContent)
        case .archives: return t.conforms(to: .archive) || t.conforms(to: .diskImage)
        default: return false
        }
    }
}

@MainActor
final class FolderRules: ObservableObject {
    static let shared = FolderRules()
    let rules = Saved("folders", [FolderRule]())
    private var sources: [String: (DispatchSourceFileSystemObject, Set<String>)] = [:]
    private static func names(_ p: String) -> Set<String>? { (try? FileManager.default.contentsOfDirectory(atPath: p)).map(Set.init) }
    func add() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.prompt = "Watch"
        guard p.runModal() == .OK, let u = p.url else { return }
        rules.value.append(FolderRule(path: u.path))
        objectWillChange.send()
        update()
    }
    func remove(_ r: FolderRule) {
        rules.value.removeAll { $0.id == r.id }
        objectWillChange.send()
        update()
    }
    func update() {
        let want = Set(rules.value.map(\.path))
        for (p, s) in sources where !want.contains(p) {
            s.0.cancel()
            sources[p] = nil
        }
        for p in want where sources[p] == nil {
            guard let n = Self.names(p) else { continue }
            let fd = Darwin.open(p, O_EVTONLY)
            guard fd >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            s.setEventHandler { MainActor.assumeIsolated { FolderRules.shared.scan(p) } }
            s.setCancelHandler { Darwin.close(fd) }
            s.resume()
            sources[p] = (s, n)
        }
    }
    private func scan(_ p: String) {
        guard let was = sources[p]?.1, let now = Self.names(p) else { return }
        sources[p]?.1 = now
        for n in Watchers.finished(before: was, now: now) { settle(URL(fileURLWithPath: p).appendingPathComponent(n), -1, 0) }
    }
    /// Waits until a file has stopped growing.
    private func settle(_ u: URL, _ last: Int, _ tries: Int) {
        guard let s = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int else { return }
        if s == last {
            if rules.value.contains(where: { $0.matches(u) }) { Hub.shared.tray.add([u]) }
            return
        }
        if tries < 1200 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self.settle(u, s, tries + 1) } }
        }
    }
}
