import Combine
import SwiftUI

/// Songs and shows that played for at least 30 seconds. Kept only on this Mac, and only once turned on.
struct Play: Codable, Equatable, Identifiable {
    var id = UUID()
    let title: String, artist: String, app: String, at: Date, seconds: Double
}

struct Recap: Equatable {
    var minutes = 0, plays = 0, song: String?, artist: String?, songs: [(name: String, count: Int)] = []
    static func == (a: Recap, b: Recap) -> Bool { a.minutes == b.minutes && a.plays == b.plays && a.song == b.song && a.artist == b.artist }
    init(_ p: [Play], since: Date) {
        let l = p.filter { $0.at >= since }
        plays = l.count
        minutes = Int(l.map(\.seconds).reduce(0, +) / 60)
        func top(_ k: (Play) -> String, by v: (Play) -> Double) -> [(String, Double)] {
            Dictionary(grouping: l.filter { !k($0).isEmpty }, by: k).mapValues { $0.map(v).reduce(0, +) }.sorted {
                $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
            }
        }
        artist = top({ $0.artist }, by: { $0.seconds }).first?.0
        songs = top({ $0.title }, by: { _ in 1 }).prefix(5).map { ($0.0, Int($0.1)) }
        song = songs.first?.name
    }
}

@MainActor
final class Listening: ObservableObject {
    static let shared = Listening()
    let plays = Saved("listening", [Play]())
    private var sink: AnyCancellable?, now: Media.Track?, began: Date?, heard = 0.0, start = Date()
    func update() {
        if !Prefs.listening {
            finish()
            sink = nil
            return
        }
        if sink == nil { sink = Hub.shared.media.$track.sink { [weak self] t in self?.hear(t) } }
    }
    func hear(_ t: Media.Track?, at d: Date = Date()) {
        if t?.key != now?.key {
            finish(at: d)
            now = t
            heard = 0
            start = d
        }
        if t?.playing == true {
            if began == nil { began = d }
        } else if let b = began {
            heard += d.timeIntervalSince(b)
            began = nil
        }
    }
    func finish(at d: Date = Date()) {
        if let b = began {
            heard += d.timeIntervalSince(b)
            began = nil
        }
        if let t = now, heard >= 30, !t.title.isEmpty {
            plays.value.insert(
                Play(
                    title: t.title, artist: t.artist, app: t.app, at: start, seconds: t.duration > 0 ? min(heard, t.duration * 20) : heard),
                at: 0)
            if plays.value.count > 5000 { plays.value.removeLast(plays.value.count - 5000) }
        }
        now = nil
        heard = 0
    }
    func quit() {
        finish()
        plays.flush()
    }
}

struct ListeningTab: View {
    @ObservedObject private var l = Listening.shared.plays
    @AppStorage("listening") private var on = false
    @AppStorage("listeningSpan") private var span = 7
    var body: some View {
        if !on {
            Empty(
                symbol: "music.note.list", title: "What you’ve been playing",
                detail: "Remembers each song, podcast and video that plays for 30 seconds or more. It stays on this Mac.", button: "Start"
            ) {
                on = true
                Listening.shared.update()
            }
        } else {
            let since = Calendar.current.date(byAdding: .day, value: -span, to: Date())!
            let r = Recap(l.value, since: since)
            HStack(spacing: 8) {
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            ForEach([(7, "Week"), (30, "Month"), (365, "Year")], id: \.0) { n, t in
                                OptionPill(t, on: span == n) { span = n }
                            }
                        }.padding(.bottom, 6)
                        Text("\(r.minutes) min").font(.system(size: 30, weight: .semibold)).monospacedDigit()
                        if let a = r.artist {
                            Text(a).font(.system(size: 13, weight: .semibold)).lineLimit(1).padding(.top, 6)
                            Text("Most played artist").font(.system(size: 12)).foregroundStyle(Look.dim)
                        }
                        if let s = r.song {
                            Text(s).font(.system(size: 13, weight: .semibold)).lineLimit(1).padding(.top, 6)
                            Text("Most played").font(.system(size: 12)).foregroundStyle(Look.dim)
                        }
                        Spacer(minLength: 0)
                        HStack {
                            if r.plays > 0 { Pill("Save Picture") { RecapCard.save(r, span) } }
                            Spacer()
                            Menu {
                                Button("Stop Remembering") {
                                    on = false
                                    Listening.shared.update()
                                }
                                Button("Clear History") { l.value = [] }
                            } label: {
                                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
                            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
                        }
                    }
                }.frame(width: 250)
                if l.value.isEmpty {
                    Empty(symbol: "music.note", title: "Play something", detail: "It appears here when it ends.")
                } else {
                    Rows {
                        ForEach(l.value.prefix(60)) { p in
                            Row(height: 46) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.title).fontWeight(.medium)
                                    if !p.artist.isEmpty { Text(p.artist).font(.system(size: 12)).foregroundStyle(Look.dim) }
                                }.lineLimit(1)
                                Spacer(minLength: 8)
                                Text(
                                    p.at, format: Calendar.current.isDateInToday(p.at) ? .dateTime.hour().minute() : .dateTime.day().month()
                                ).font(.system(size: 12)).foregroundStyle(Look.dim)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A picture of the recap to share.
struct RecapCard: View {
    let recap: Recap, span: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(span == 7 ? "My week in music" : span == 30 ? "My month in music" : "My year in music").font(
                .system(size: 26, weight: .semibold)
            ).foregroundStyle(Look.accent)
            Text("\(recap.minutes)").font(.system(size: 112, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                .padding(.top, 24)
            Text("minutes").font(.system(size: 26)).foregroundStyle(Look.dim)
            Spacer()
            if let a = recap.artist {
                Text("Most played artist").font(.system(size: 20)).foregroundStyle(Look.dim)
                Text(a).font(.system(size: 34, weight: .semibold)).lineLimit(1).padding(.bottom, 24)
            }
            ForEach(recap.songs, id: \.name) { s in
                HStack {
                    Text(s.name).lineLimit(1)
                    Spacer(minLength: 16)
                    Text(s.count == 1 ? "once" : "\(s.count) times").foregroundStyle(Look.dim)
                }.font(.system(size: 22, weight: .medium)).padding(.vertical, 6)
            }
        }
        .padding(56).frame(width: 640, height: 800, alignment: .leading).background(Color.black).foregroundStyle(.white)
    }
    @MainActor static func picture(_ r: Recap, _ span: Int) -> CGImage? {
        let i = ImageRenderer(content: RecapCard(recap: r, span: span).environment(\.colorScheme, .dark))
        i.scale = 2
        return i.cgImage
    }
    @MainActor static func save(_ r: Recap, _ span: Int) {
        guard let i = picture(r, span) else { return NSSound.beep() }
        Capture.shared.keep(i, "Listening", "Picture copied")
    }
}
