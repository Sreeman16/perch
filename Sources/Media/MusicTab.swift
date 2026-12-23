import SwiftUI

struct MusicTab: View {
    @ObservedObject var media: Media
    @ObservedObject private var sound = Hub.shared.sound
    @ObservedObject private var lyrics = Hub.shared.lyrics
    @AppStorage("lyrics") private var wantLyrics = false
    @State private var dragged: Double?
    var body: some View {
        if let t = media.track {
            HStack(spacing: 24) {
                Art(media: media, side: 208)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.title).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                            Text([t.artist, t.album].filter { !$0.isEmpty }.joined(separator: ", ")).font(.system(size: 13))
                                .foregroundStyle(Look.dim).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Round("waveform.badge.magnifyingglass", "Name the song playing around you") { SongFinder.shared.find() }
                        Round(
                            "quote.bubble", wantLyrics ? "Hide lyrics" : "Show lyrics (sends title and artist to lrclib.net)",
                            on: wantLyrics
                        ) {
                            wantLyrics.toggle()
                            lyrics.load(media.track)
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 0.5)) { c in
                        let now = dragged ?? media.elapsed(at: c.date)
                        VStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: 3) {
                                if wantLyrics, !lyrics.lines.isEmpty {
                                    let i = lyrics.index(at: now)
                                    Text(i.map { lyrics.lines[$0].text } ?? "").font(.system(size: 14, weight: .semibold)).foregroundStyle(
                                        media.tint
                                    ).lineLimit(1)
                                    Text(lyrics.lines.dropFirst((i ?? -1) + 1).first?.text ?? "").font(.system(size: 13)).foregroundStyle(
                                        Look.dim
                                    ).lineLimit(1)
                                }
                            }
                            .frame(maxHeight: .infinity)
                            if t.duration > 0 {
                                Track(value: now / t.duration, color: media.tint) { v, done in
                                    dragged = done ? nil : v * t.duration
                                    if done { media.seek(v * t.duration) }
                                }.accessibilityLabel("Position")
                                HStack {
                                    Text(clock(now.rounded(.down)))
                                    Spacer()
                                    Text(clock(t.duration))
                                }.font(.system(size: 11)).monospacedDigit().foregroundStyle(Look.dim)
                            }
                        }
                    }
                    Transport(media: media, size: 20).frame(maxWidth: .infinity).padding(.vertical, 6)
                    HStack(spacing: 10) {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 11)).foregroundStyle(Look.dim)
                        Track(value: Double(sound.muted ? 0 : sound.volume)) { v, _ in sound.setVolume(Float(v)) }.accessibilityLabel(
                            "Volume")
                        Menu {
                            ForEach(sound.outputs) { o in
                                Button {
                                    sound.use(o)
                                } label: {
                                    if o.name == sound.output { Label(o.name, systemImage: "checkmark") } else { Text(o.name) }
                                }
                            }
                        } label: {
                            Text(sound.output).font(.system(size: 12))
                        }
                        .menuStyle(.borderlessButton).fixedSize().help("Where sound plays")
                    }
                }
                .frame(height: 208)
            }
            .contextMenu { Button("Open \(t.app)") { media.openApp() } }
        } else {
            NothingPlaying()
        }
    }
}
