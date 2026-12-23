import QuickLookThumbnailing
import SwiftUI

/// Files parked in the notch. Only their locations are kept; originals never move.
@MainActor
final class Tray: ObservableObject {
    /// A bookmark finds a file again after it is moved or renamed.
    struct Kept: Codable { let path: String, mark: Data? }
    @Published private(set) var files: [URL] = [] { didSet { if files != oldValue { save() } } }
    /// What was cleared last, so it can be put back.
    @Published private(set) var cleared: [URL] = []
    private let kept = Saved("tray", [Kept]())
    init() {
        guard Prefs.keepFiles else { return }
        files = kept.value.compactMap(Self.find).filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    private func save() {
        let had = Dictionary(kept.value.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        kept.value = Prefs.keepFiles ? files.map { had[$0.path] ?? Kept(path: $0.path, mark: try? $0.bookmarkData()) } : []
    }
    func flush() { kept.flush() }
    func add(_ u: [URL]) { for f in u.map(\.standardizedFileURL) where !files.contains(f) { files.append(f) } }
    func remove(_ u: URL) { files.removeAll { $0 == u } }
    func clear() {
        if !files.isEmpty {
            cleared = files
            Shelves.shared.remember(files)
        }
        files = []
    }
    /// Puts a kept shelf here. What was here is kept as a recent one.
    func open(_ s: Shelves.Kept) {
        let f = s.found
        guard !f.isEmpty else { return NSSound.beep() }
        if !files.isEmpty { Shelves.shared.remember(files) }
        cleared = []
        files = f
    }
    static func find(_ k: Kept) -> URL? {
        if FileManager.default.fileExists(atPath: k.path) { return URL(fileURLWithPath: k.path) }
        var old = false
        return k.mark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &old)
        }?.standardizedFileURL
    }
    func putBack() {
        let c = cleared
        cleared = []
        add(c)
    }
    func swap(_ a: URL, for b: URL) {
        let n = b.standardizedFileURL
        if let i = files.firstIndex(of: a) { if files.contains(n) { files.remove(at: i) } else { files[i] = n } }
    }
    func prune() { files.removeAll { !FileManager.default.fileExists(atPath: $0.path) } }
}

struct FilesTab: View {
    @ObservedObject var island: Island
    @ObservedObject private var tray = Hub.shared.tray
    @ObservedObject private var jobs = FileJobs.shared
    let act: (IslandController.Act) -> Void
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(island.dropping ? Look.raised : Look.card)
            if tray.files.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 28, weight: .medium)).foregroundStyle(
                        island.dropping ? Look.accent : Look.dim)
                    Text(island.dropping ? "Let go to add" : "Drag files, links or text onto the notch").font(
                        .system(size: 13, weight: .semibold))
                    if !island.dropping {
                        HStack(spacing: 8) {
                            if !tray.cleared.isEmpty { Pill("Put Back \(tray.cleared.count)") { tray.putBack() } }
                            ShelvesMenu()
                        }.padding(.top, 4)
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) { ForEach(tray.files, id: \.self) { FileCell(url: $0) } }.padding(.horizontal, 10)
                    }
                    HStack(spacing: 8) {
                        Text(jobs.busy ?? "\(tray.files.count) \(tray.files.count == 1 ? "file" : "files")").font(.system(size: 12))
                            .foregroundStyle(Look.dim)
                        Spacer()
                        DragAll(files: tray.files).fixedSize()
                        Pill("AirDrop") { jobs.airDrop(tray.files) }
                        Pill("LocalSend") { act(.tab(.nearby)) }
                        ShelvesMenu()
                        MoreMenu(files: tray.files)
                        Pill("Clear") { tray.clear() }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 12)
                }
            }
        }
    }
}

/// A small picture of the file itself, or its icon.
struct Thumb: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit).clipShape(
            RoundedRectangle(cornerRadius: image == nil ? 0 : 6, style: .continuous)
        )
        .task(id: url) {
            let r = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 58, height: 58), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: r).nsImage
        }
    }
}

struct FileCell: View {
    let url: URL
    @State private var over = false
    var body: some View {
        VStack(spacing: 6) {
            Thumb(url: url).frame(width: 58, height: 58)
            Text(url.lastPathComponent).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
        }
        .frame(width: 92, height: 108)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(over ? Look.raised : .clear))
        .overlay(alignment: .topTrailing) {
            if over {
                Button {
                    Hub.shared.tray.remove(url)
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.white).padding(4)
                }
                .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove \(url.lastPathComponent)")
            }
        }
        .onHover { over = $0 }
        .onDrag { NSItemProvider(object: url as NSURL) }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .contextMenu {
            FileMenu(files: [url])
            Divider()
            Button("Remove from Files") { Hub.shared.tray.remove(url) }
        }
        .help(url.lastPathComponent)
    }
}
