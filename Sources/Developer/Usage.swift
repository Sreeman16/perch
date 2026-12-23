import CoreMediaIO
import SwiftUI

struct UsageTab: View {
    @ObservedObject private var u = Hub.shared.usage
    @ObservedObject private var book = Hub.shared.usage.book
    var body: some View {
        let days = (0..<7).reversed().map { ($0, u.day($0)) }
        let top = max(1, days.map(\.1.total).max() ?? 1)
        let week = days.reduce(0) { $0 + $1.1.total }
        HStack(spacing: 8) {
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Claude Code").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        if u.reading { ProgressView().controlSize(.small) }
                    }
                    HStack(spacing: 26) {
                        figure("Today", u.day(0).total)
                        figure("Last 7 days", week)
                    }.padding(.top, 4)
                    Spacer(minLength: 10)
                    HStack(alignment: .bottom, spacing: 10) {
                        ForEach(days, id: \.0) { ago, d in
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(ago == 0 ? Look.accent : Look.raised).frame(
                                    height: max(3, 96 * CGFloat(d.total) / CGFloat(top)))
                                Text(
                                    Calendar.current.date(byAdding: .day, value: -ago, to: Date())!, format: .dateTime.weekday(.abbreviated)
                                ).font(.system(size: 10.5)).foregroundStyle(Look.dim)
                            }
                            .help("\(Usage.short(d.input)) in, \(Usage.short(d.output)) out, \(Usage.short(d.cached)) from cache")
                            .accessibilityLabel("\(d.total) tokens")
                        }
                    }
                    Text("Tokens in and out, without cache reads").font(.system(size: 11)).foregroundStyle(Look.dim).padding(.top, 4)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Codex").font(.system(size: 13, weight: .semibold))
                    if u.codex.isEmpty { Text("No limits reported in the last week").font(.system(size: 12.5)).foregroundStyle(Look.dim) }
                    ForEach(u.codex, id: \.name) { l in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(l.name).font(.system(size: 12.5))
                                Spacer()
                                Text("\(Int((l.used * 100).rounded()))% used").font(.system(size: 12.5, weight: .semibold))
                                    .monospacedDigit()
                            }
                            GeometryReader { g in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Look.raised)
                                    Capsule().fill(l.used > 0.8 ? Look.accent : .white).frame(width: g.size.width * min(1, l.used))
                                }
                            }.frame(height: 5)
                            if l.resets > Date() {
                                Text("Resets \(l.resets.formatted(.relative(presentation: .named)))").font(.system(size: 11))
                                    .foregroundStyle(Look.dim)
                            }
                        }
                    }
                }
            }
            .frame(width: 236)
        }
        .onAppear { u.refresh() }
    }
    private func figure(_ n: String, _ v: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Usage.short(v)).font(.system(size: 26, weight: .semibold)).monospacedDigit()
            Text(n).font(.system(size: 12)).foregroundStyle(Look.dim)
        }
    }
}

/// Adds up the token counts Claude Code writes on this Mac, and the limits Codex last reported. Nothing is sent anywhere.
@MainActor
final class Usage: ObservableObject {
    struct Day: Codable, Equatable {
        var input = 0, output = 0, cached = 0
        var total: Int { input + output }
    }
    struct Limit: Equatable { let name: String, used: Double, resets: Date }
    struct Mark: Codable { var offset: UInt64, last: String }
    struct Book: Codable { var days: [String: Day] = [:], files: [String: Mark] = [:] }
    @Published private(set) var reading = false
    @Published private(set) var codex: [Limit] = []
    let book = Saved("usage", Book())
    nonisolated static let home =
        ProcessInfo.processInfo.environment["PERCH_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser

    nonisolated static func key(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }
    func day(_ ago: Int) -> Day { book.value.days[Self.key(Calendar.current.date(byAdding: .day, value: -ago, to: Date())!)] ?? Day() }

    func refresh() {
        guard !reading else { return }
        reading = true
        let start = book.value
        Task { @MainActor in
            let r = await Task.detached(priority: .utility) {
                (
                    Self.scan(Self.home.appendingPathComponent(".claude/projects"), start),
                    Self.limits(Self.home.appendingPathComponent(".codex/sessions"))
                )
            }.value
            book.value = r.0
            codex = r.1
            reading = false
        }
    }
    private nonisolated static func recent(_ dir: URL, days: Int) -> [(URL, Date, UInt64)] {
        let cut = Date().addingTimeInterval(Double(-days) * 86400)
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
        var out: [(URL, Date, UInt64)] = []
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "jsonl", let v = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                let m = v.contentModificationDate, m > cut
            else { continue }
            out.append((u, m, UInt64(v.fileSize ?? 0)))
        }
        return out
    }
    /// Reads only what was added since last time.
    nonisolated static func scan(_ dir: URL, _ b: Book) -> Book {
        var b = b
        let needle = Data(#""type":"assistant""#.utf8)
        let iso = ISO8601DateFormatter()
        let cut = key(Date().addingTimeInterval(-8 * 86400))
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for (u, _, size) in recent(dir, days: 8) {
            var m = b.files[u.path] ?? Mark(offset: 0, last: "")
            if m.offset > size { m = Mark(offset: size, last: "") }  // the file was replaced; don't count it twice
            guard m.offset < size, let h = try? FileHandle(forReadingFrom: u) else { continue }
            defer { try? h.close() }
            try? h.seek(toOffset: m.offset)
            var rest = Data()
            while let chunk = autoreleasepool(invoking: { try? h.read(upToCount: 4 << 20) }), !chunk.isEmpty {
                rest.append(chunk)
                var from = rest.startIndex
                while let n = rest[from...].firstIndex(of: 10) {
                    let line = rest[from..<n]
                    from = n + 1
                    guard line.range(of: needle) != nil else { continue }
                    autoreleasepool {
                        guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                            let msg = j["message"] as? [String: Any], let us = msg["usage"] as? [String: Any],
                            let id = msg["id"] as? String, id != m.last,
                            let ts = j["timestamp"] as? String, let d = iso.date(from: ts)
                        else { return }
                        m.last = id  // one reply is written as several lines with the same totals
                        let k = key(d)
                        guard k >= cut else { return }
                        func n(_ x: String) -> Int { (us[x] as? NSNumber)?.intValue ?? 0 }
                        b.days[k, default: Day()].input += n("input_tokens") + n("cache_creation_input_tokens")
                        b.days[k, default: Day()].output += n("output_tokens")
                        b.days[k, default: Day()].cached += n("cache_read_input_tokens")
                    }
                }
                m.offset += UInt64(from - rest.startIndex)
                rest = Data(rest[from...])
            }
            b.files[u.path] = m
        }
        b.days = b.days.filter { $0.key >= cut }
        b.files = b.files.filter { FileManager.default.fileExists(atPath: $0.key) }
        return b
    }
    nonisolated static func limits(_ dir: URL) -> [Limit] {
        for (u, _, _) in recent(dir, days: 8).sorted(by: { $0.1 > $1.1 }).prefix(5) {
            guard let s = try? String(contentsOf: u, encoding: .utf8),
                let l = s.split(separator: "\n").last(where: { $0.contains("\"rate_limits\"") }),
                let j = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any],
                let r = (j["payload"] as? [String: Any])?["rate_limits"] as? [String: Any]
            else { continue }
            return ["primary", "secondary"].compactMap { k in
                guard let p = r[k] as? [String: Any], let v = (p["used_percent"] as? NSNumber)?.doubleValue,
                    let t = (p["resets_at"] as? NSNumber)?.doubleValue, let w = (p["window_minutes"] as? NSNumber)?.intValue
                else { return nil }
                let at = Date(timeIntervalSince1970: t)
                return Limit(
                    name: w >= 1440 ? "\(w / 1440)-day limit" : "\(w / 60)-hour limit", used: at < Date() ? 0 : v / 100, resets: at)
            }
        }
        return []
    }
    nonisolated static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 1000 ? String(format: "%.0fK", Double(n) / 1000) : "\(n)"
    }
}
