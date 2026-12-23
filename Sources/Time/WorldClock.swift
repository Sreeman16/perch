import SwiftUI

struct City: Codable, Equatable, Identifiable {
    var id: String { name }
    let name: String, zone: String
    /// "Tomorrow, 5 h ahead"
    func gap(at d: Date, from home: TimeZone = .current) -> String {
        guard let z = TimeZone(identifier: zone) else { return "" }
        let m = (z.secondsFromGMT(for: d) - home.secondsFromGMT(for: d)) / 60
        var a = Calendar(identifier: .gregorian)
        var b = a
        a.timeZone = z
        b.timeZone = home
        let x = a.dateComponents([.year, .month, .day], from: d)
        let y = b.dateComponents([.year, .month, .day], from: d)
        let day = (x.year!, x.month!, x.day!) == (y.year!, y.month!, y.day!) ? "Today" : m > 0 ? "Tomorrow" : "Yesterday"
        let t = abs(m) % 60 == 0 ? "\(abs(m) / 60) h" : "\(abs(m) / 60) h \(abs(m) % 60) min"
        return m == 0 ? "Same time" : "\(day), \(t) \(m > 0 ? "ahead" : "behind")"
    }
    /// "+5:30", for tight places.
    func short(at d: Date, from home: TimeZone = .current) -> String {
        guard let z = TimeZone(identifier: zone) else { return "" }
        let m = (z.secondsFromGMT(for: d) - home.secondsFromGMT(for: d)) / 60
        return m == 0 ? "Same" : (m > 0 ? "+" : "−") + String(format: "%d:%02d", abs(m) / 60, abs(m) % 60)
    }
    func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: zone)
        f.dateStyle = .none
        f.timeStyle = .short
        return f.string(from: d)
    }
    func light(_ d: Date) -> Bool {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone) ?? .current
        return (6..<18).contains(c.component(.hour, from: d))
    }
}

@MainActor
final class Cities: ObservableObject {
    static let shared = Cities()
    let list = Saved("cities", [City]())
    nonisolated static let known: [City] = TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") }.map {
        City(name: $0.split(separator: "/").last!.replacingOccurrences(of: "_", with: " "), zone: $0)
    }
    nonisolated static func find(_ q: String) -> [City] {
        let l = q.trimmingCharacters(in: .whitespaces).lowercased()
        return l.isEmpty
            ? []
            : Array(
                (known.filter { $0.name.lowercased().hasPrefix(l) } + known.filter { $0.name.lowercased().contains(" " + l) }).prefix(4))
    }
    func add(_ c: City) { if !list.value.contains(where: { $0.name == c.name }) { list.value.append(c) } }
    /// Any other city is looked up by name.
    func look(_ q: String) async -> Bool {
        if let c = Self.known.first(where: { $0.name.lowercased() == q.lowercased() }) {
            add(c)
            return true
        }
        let r = await Web.json("https://geocoding-api.open-meteo.com/v1/search", [("name", q), ("count", "1")])
        guard let x = ((r.json as? [String: Any])?["results"] as? [[String: Any]])?.first, let n = x["name"] as? String,
            let z = x["timezone"] as? String, TimeZone(identifier: z) != nil
        else { return false }
        add(City(name: n, zone: z))
        return true
    }
}

struct WorldTab: View {
    @ObservedObject private var cities = Cities.shared.list
    @State private var q = ""
    @State private var none = false
    @State private var shift = 0.0
    var body: some View {
        VStack(spacing: 8) {
            Field(prompt: none ? "No city found. Try another name" : "Add a city", text: $q) {
                let t = q.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty {
                    Task { @MainActor in
                        none = !(await Cities.shared.look(t))
                        q = ""
                    }
                }
            }
            let hits = Cities.find(q)
            if !hits.isEmpty {
                HStack(spacing: 6) {
                    ForEach(hits) { c in
                        Pill(c.name) {
                            Cities.shared.add(c)
                            q = ""
                        }
                    }
                    Spacer()
                }
            }
            if cities.value.isEmpty {
                Empty(
                    symbol: "globe.americas.fill", title: "What time is it there?",
                    detail: "Cities that aren’t on the built-in list are looked up on open-meteo.com by name.")
            } else {
                TimelineView(.everyMinute) { c in
                    let d = c.date.addingTimeInterval(shift * 3600)
                    Rows {
                        ForEach(cities.value) { x in
                            Row(height: 44) {
                                Image(systemName: x.light(d) ? "sun.max.fill" : "moon.fill").font(.system(size: 13)).foregroundStyle(
                                    x.light(d) ? .yellow : Look.dim
                                ).frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(x.name).fontWeight(.semibold)
                                    Text(x.gap(at: d)).font(.system(size: 12)).foregroundStyle(Look.dim)
                                }
                                Spacer()
                                Text(x.time(d)).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                                Round("xmark", "Remove \(x.name)", side: 22) { cities.value.removeAll { $0 == x } }
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Text(shift == 0 ? "Now" : "In \(Int(shift)) h").font(.system(size: 12, weight: .semibold)).monospacedDigit().frame(
                        width: 52, alignment: .leading)
                    Track(value: shift / 24) { v, _ in shift = (v * 24).rounded() }.accessibilityLabel("Look ahead")
                    if shift != 0 { Pill("Now") { shift = 0 } }
                }.padding(.horizontal, 6)
            }
        }
    }
}
