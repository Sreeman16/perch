import SwiftUI

/// Off until a city is typed in Settings. Only that city name is sent, to open-meteo.com.
@MainActor
final class Weather: ObservableObject {
    struct Hour: Equatable { var label: String, code: Int, day: Bool, temp: Int }
    struct Day: Equatable { var label: String, code: Int, high: Int, low: Int }
    struct Now: Equatable {
        var temp: Int, high: Int, low: Int, code: Int, day: Bool, place: String, hours: [Hour] = [], days: [Day] = [], sun: Sun?
    }
    /// Minutes after midnight in the city, and how far that city is from UTC.
    struct Sun: Equatable {
        var rise: Int, set: Int, offset: Int, riseText: String, setText: String
        func now(_ d: Date) -> Int { ((Int(d.timeIntervalSince1970) + offset) % 86400 + 86400) % 86400 / 60 }
    }
    @Published private(set) var now: Now?
    @Published private(set) var failed = false
    private var fetched: (String, Date)?

    func refresh() {
        let city = Prefs.city.trimmingCharacters(in: .whitespaces)
        let f = Prefs.fahrenheit
        guard !city.isEmpty else {
            now = nil
            failed = false
            fetched = nil
            return
        }
        let key = "\(city)|\(f)"
        if let l = fetched, l.0 == key, Date().timeIntervalSince(l.1) < 1200 { return }
        fetched = (key, Date())
        Task { @MainActor in
            do {
                now = try await Self.load(city, fahrenheit: f)
                failed = false
            } catch {
                failed = true
                fetched = nil
            }
        }
    }
    nonisolated static func load(_ city: String, fahrenheit: Bool) async throws -> Now {
        struct Geo: Decodable {
            struct R: Decodable { let latitude, longitude: Double, name: String }
            let results: [R]?
        }
        struct Fore: Decodable {
            struct C: Decodable { let temperature_2m: Double, weather_code: Int, is_day: Int }
            struct H: Decodable { let time: [String], temperature_2m: [Double], weather_code, is_day: [Int] }
            struct D: Decodable {
                let time: [String], weather_code: [Int], temperature_2m_max, temperature_2m_min: [Double], sunrise, sunset: [String]?
            }
            let current: C, hourly: H, daily: D, utc_offset_seconds: Int?
        }
        func get<T: Decodable>(_ host: String, _ path: String, _ q: [String: String]) async throws -> T {
            var c = URLComponents()
            c.scheme = "https"
            c.host = host
            c.path = path
            c.queryItems = q.map { URLQueryItem(name: $0, value: $1) }
            return try JSONDecoder().decode(T.self, from: try await URLSession.shared.data(from: c.url!).0)
        }
        let g: Geo = try await get("geocoding-api.open-meteo.com", "/v1/search", ["name": city, "count": "1"])
        guard let p = g.results?.first else { throw URLError(.cannotFindHost) }
        let w: Fore = try await get(
            "api.open-meteo.com", "/v1/forecast",
            [
                "latitude": "\(p.latitude)", "longitude": "\(p.longitude)", "current": "temperature_2m,weather_code,is_day",
                "hourly": "temperature_2m,weather_code,is_day", "forecast_hours": "4",
                "daily": "weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset", "forecast_days": "4", "timezone": "auto",
                "temperature_unit": fahrenheit ? "fahrenheit" : "celsius",
            ])
        // Times come back in the city's own clock, so they are read and shown without converting.
        func label(_ s: String, _ from: String, _ to: String) -> String {
            let i = DateFormatter()
            i.locale = Locale(identifier: "en_US_POSIX")
            i.timeZone = .gmt
            i.dateFormat = from
            let o = DateFormatter()
            o.timeZone = .gmt
            o.setLocalizedDateFormatFromTemplate(to)
            return i.date(from: s).map(o.string(from:)) ?? ""
        }
        func r(_ a: [Double], _ i: Int) -> Int { a.indices.contains(i) ? Int(a[i].rounded()) : 0 }
        let h = w.hourly
        let d = w.daily
        let hours = h.time.indices.prefix(4).map { i in
            Hour(
                label: i == 0 ? "Now" : label(h.time[i], "yyyy-MM-dd'T'HH:mm", "j"), code: h.weather_code[i], day: h.is_day[i] == 1,
                temp: r(h.temperature_2m, i))
        }
        let days = d.time.indices.prefix(4).map { i in
            Day(
                label: i == 0 ? "Today" : label(d.time[i], "yyyy-MM-dd", "EEE"), code: d.weather_code[i], high: r(d.temperature_2m_max, i),
                low: r(d.temperature_2m_min, i))
        }
        func minutes(_ s: String) -> Int? {
            let p = s.suffix(5).split(separator: ":").compactMap { Int($0) }
            return p.count == 2 ? p[0] * 60 + p[1] : nil
        }
        var sun: Sun?
        if let a = d.sunrise?.first, let b = d.sunset?.first, let x = minutes(a), let y = minutes(b), y > x {
            sun = Sun(
                rise: x, set: y, offset: w.utc_offset_seconds ?? 0, riseText: label(a, "yyyy-MM-dd'T'HH:mm", "jmm"),
                setText: label(b, "yyyy-MM-dd'T'HH:mm", "jmm"))
        }
        return Now(
            temp: Int(w.current.temperature_2m.rounded()), high: Int((w.daily.temperature_2m_max.first ?? 0).rounded()),
            low: Int((w.daily.temperature_2m_min.first ?? 0).rounded()),
            code: w.current.weather_code, day: w.current.is_day == 1, place: p.name, hours: hours, days: days, sun: sun)
    }
    nonisolated static func describe(_ code: Int, day: Bool) -> (symbol: String, text: String) {
        switch code {
        case 0: return (day ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case 1, 2: return (day ? "cloud.sun.fill" : "cloud.moon.fill", "Partly cloudy")
        case 3: return ("cloud.fill", "Cloudy")
        case 45, 48: return ("cloud.fog.fill", "Fog")
        case 51...57: return ("cloud.drizzle.fill", "Drizzle")
        case 61...67, 80...82: return ("cloud.rain.fill", "Rain")
        case 71...77, 85, 86: return ("cloud.snow.fill", "Snow")
        case 95...99: return ("cloud.bolt.rain.fill", "Storm")
        default: return ("cloud.fill", "Weather")
        }
    }
}
