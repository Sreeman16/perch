import Combine
import SwiftUI

/// The line being sung, near the bottom of the screen. Clicks go through it.
@MainActor
enum LyricsBar {
    private static var panel: IslandPanel?, sink: AnyCancellable?
    static func update() {
        guard Prefs.desktopLyrics, Prefs.lyrics else {
            sink = nil
            panel?.orderOut(nil)
            return
        }
        let h = Hub.shared
        if sink == nil {
            sink = h.lyrics.$lines.combineLatest(h.media.$track).receive(on: RunLoop.main).sink { l, t in
                MainActor.assumeIsolated { show(!l.isEmpty && t?.playing == true) }
            }
        }
    }
    static func show(_ on: Bool) {
        guard on else {
            panel?.orderOut(nil)
            return
        }
        if panel == nil {
            let p = IslandPanel(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 96), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: LyricsLine(media: Hub.shared.media, lyrics: Hub.shared.lyrics))
            panel = p
        }
        if let s = NSScreen.main?.visibleFrame {
            panel?.setFrame(NSRect(x: s.midX - 450, y: s.minY + 24, width: 900, height: 96), display: true)
        }
        panel?.orderFrontRegardless()
    }
    static var window: NSWindow? { panel }
}

struct LyricsLine: View {
    @ObservedObject var media: Media
    @ObservedObject var lyrics: Lyrics
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { c in
            let i = lyrics.index(at: media.elapsed(at: c.date))
            VStack(spacing: 4) {
                Text(i.map { lyrics.lines[$0].text } ?? "").font(.system(size: 28, weight: .semibold)).foregroundStyle(.white)
                Text(lyrics.lines.dropFirst((i ?? -1) + 1).first?.text ?? "").font(.system(size: 17, weight: .medium)).foregroundStyle(
                    .white.opacity(0.75))
            }
            .lineLimit(1).minimumScaleFactor(0.6).shadow(color: .black.opacity(0.9), radius: 3, y: 1).shadow(
                color: .black.opacity(0.5), radius: 12
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

/// Synced lyrics from lrclib.net. Off until turned on, because it sends the song's title and artist.
@MainActor
final class Lyrics: ObservableObject {
    struct Line: Equatable { let at: Double, text: String }
    @Published private(set) var lines: [Line] = []
    private var key = ""

    func load(_ t: Media.Track?) {
        guard Prefs.lyrics, let t, !t.artist.isEmpty else {
            lines = []
            key = ""
            return
        }
        guard t.key != key else { return }
        key = t.key
        lines = []
        let want = key
        Task { @MainActor in
            let l = await Self.fetch(t.title, t.artist)
            if key == want { lines = l }
        }
    }
    nonisolated static func fetch(_ title: String, _ artist: String) async -> [Line] {
        struct R: Decodable { let syncedLyrics: String? }
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        guard let u = c.url, let (d, _) = try? await URLSession.shared.data(from: u), let r = try? JSONDecoder().decode(R.self, from: d)
        else { return [] }
        return parse(r.syncedLyrics ?? "")
    }
    nonisolated static func parse(_ s: String) -> [Line] {
        s.split(separator: "\n").compactMap { l in
            guard let m = l.wholeMatch(of: #/\[(\d+):(\d+(?:\.\d+)?)\]\s*(.*)/#), let a = Double(m.1), let b = Double(m.2) else {
                return nil
            }
            return Line(at: a * 60 + b, text: String(m.3))
        }.sorted { $0.at < $1.at }
    }
    func index(at t: Double) -> Int? { lines.lastIndex { $0.at <= t + 0.2 } }
}
