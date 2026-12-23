import SwiftUI

/// Small helper for services that answer in JSON. Nothing is cached or kept between calls.
enum Web {
    static func json(
        _ url: String, _ query: [(String, String)] = [], headers: [String: String] = [:], body: [String: Any]? = nil, method: String? = nil
    )
        async
        -> (code: Int, json: Any?)
    {
        var c = URLComponents(string: url)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var r = URLRequest(url: c.url!)
        r.timeoutInterval = 20
        headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let method { r.httpMethod = method }
        guard let (d, a) = try? await URLSession(configuration: .ephemeral).data(for: r) else { return (0, nil) }
        return ((a as? HTTPURLResponse)?.statusCode ?? 0, try? JSONSerialization.jsonObject(with: d))
    }
    static func problem(_ code: Int, _ who: String) -> String? {
        switch code {
        case 200..<300: return nil
        case 401, 403: return "\(who) didn’t accept the key"
        case 429: return "\(who) asked to wait a little"
        default: return "Couldn’t reach \(who)"
        }
    }
}

struct WebTab: View {
    @State private var q = ""
    static let engines = [
        ("Google", "https://www.google.com/search?q="), ("DuckDuckGo", "https://duckduckgo.com/?q="),
        ("YouTube", "https://www.youtube.com/results?search_query="), ("Wikipedia", "https://en.wikipedia.org/w/index.php?search="),
        ("Maps", "https://maps.apple.com/?q="), ("GitHub", "https://github.com/search?q="), ("Amazon", "https://www.amazon.com/s?k="),
        ("Images", "https://www.google.com/search?tbm=isch&q="),
    ]
    let act: (IslandController.Act) -> Void
    var body: some View {
        VStack(spacing: 12) {
            Field(prompt: "Search the web", text: $q) { go(0) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(0..<Self.engines.count, id: \.self) { i in
                    Tile(symbol: "magnifyingglass", label: Self.engines[i].0, height: 66) { go(i) }
                }
            }
            Spacer(minLength: 0)
        }
    }
    static func url(_ i: Int, _ q: String) -> URL? {
        var s = CharacterSet.urlQueryAllowed
        s.remove(charactersIn: "&+=?#")
        return q.addingPercentEncoding(withAllowedCharacters: s).flatMap { URL(string: engines[i].1 + $0) }
    }
    private func go(_ i: Int) {
        let t = q.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty, let u = Self.url(i, t) {
            act(.close)
            NSWorkspace.shared.open(u)
        }
    }
}
