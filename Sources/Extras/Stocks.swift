import CoreMediaIO
import SwiftUI

struct StocksTab: View {
    @ObservedObject private var s = Hub.shared.stocks
    @ObservedObject private var symbols = Hub.shared.stocks.symbols
    @State private var new = ""
    var body: some View {
        VStack(spacing: 8) {
            Field(prompt: "Add a symbol, like AAPL or BTC-USD", text: $new) {
                s.add(new)
                new = ""
            }
            if symbols.value.isEmpty {
                Empty(
                    symbol: "chart.line.uptrend.xyaxis", title: "Follow a few prices",
                    detail: "Prices come from Yahoo Finance and can be delayed. Only the symbols you add are sent.")
            } else {
                Rows {
                    ForEach(symbols.value, id: \.self) { k in
                        Row(height: 48) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(k).font(.system(size: 13, weight: .semibold))
                                Text(s.quotes[k]?.name ?? (s.failed.contains(k) ? "Not found" : "Loading")).font(.system(size: 11.5))
                                    .foregroundStyle(Look.dim).lineLimit(1)
                            }.frame(width: 190, alignment: .leading)
                            if let q = s.quotes[k] {
                                Spark(values: q.line).stroke(q.change < 0 ? Look.accent : .green, lineWidth: 1.5).frame(height: 24)
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(q.price, format: .number.precision(.fractionLength(2))).font(.system(size: 13, weight: .semibold))
                                    Text(q.change, format: .percent.precision(.fractionLength(2)).sign(strategy: .always())).font(
                                        .system(size: 11.5)
                                    ).foregroundStyle(q.change < 0 ? Look.accent : .green)
                                }.monospacedDigit().frame(width: 90, alignment: .trailing)
                            } else {
                                Spacer()
                            }
                            Round("xmark", "Remove \(k)", side: 22) { s.remove(k) }
                        }
                    }
                }
            }
        }
        .onAppear { s.refresh() }
    }
}

struct Spark: Shape {
    var values: [Double]
    func path(in r: CGRect) -> Path {
        guard values.count > 1, let lo = values.min(), let hi = values.max() else { return Path() }
        var p = Path()
        for (i, v) in values.enumerated() {
            let q = CGPoint(
                x: r.minX + r.width * CGFloat(i) / CGFloat(values.count - 1), y: hi > lo ? r.maxY - r.height * (v - lo) / (hi - lo) : r.midY
            )
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        return p
    }
}

/// Prices from Yahoo Finance. Nothing is fetched until a symbol is added.
@MainActor
final class Stocks: ObservableObject {
    struct Quote: Equatable { let symbol: String, name: String, price: Double, change: Double, currency: String, line: [Double] }
    let symbols = Saved("stocks", [String]())
    @Published private(set) var quotes: [String: Quote] = [:]
    @Published private(set) var failed: Set<String> = []
    private var last = Date.distantPast
    func refresh(force: Bool = false) {
        guard force || Date().timeIntervalSince(last) > 60 else { return }
        last = Date()
        for s in symbols.value {
            Task { @MainActor in
                if let q = try? await Self.load(s) {
                    quotes[s] = q
                    failed.remove(s)
                } else {
                    failed.insert(s)
                }
            }
        }
    }
    func add(_ s: String) {
        let t = s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || ".-^=".contains($0)) }
        guard !t.isEmpty, t.count < 16, !symbols.value.contains(t) else { return }
        symbols.value.append(t)
        refresh(force: true)
    }
    func remove(_ s: String) {
        symbols.value.removeAll { $0 == s }
        quotes[s] = nil
        failed.remove(s)
    }
    nonisolated static func load(_ s: String) async throws -> Quote {
        struct R: Decodable {
            struct C: Decodable {
                struct X: Decodable {
                    struct M: Decodable {
                        let regularMarketPrice: Double, chartPreviousClose: Double?, currency: String?, shortName: String?
                    }
                    struct I: Decodable {
                        struct Q: Decodable { let close: [Double?]? }
                        let quote: [Q]
                    }
                    let meta: M, indicators: I
                }
                let result: [X]?
            }
            let chart: C
        }
        var c = URLComponents(string: "https://query1.finance.yahoo.com")!
        c.path = "/v8/finance/chart/" + s
        c.queryItems = [.init(name: "range", value: "1d"), .init(name: "interval", value: "15m")]
        var r = URLRequest(url: c.url!)
        r.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let x = try JSONDecoder().decode(R.self, from: try await URLSession.shared.data(for: r).0).chart.result?.first else {
            throw URLError(.badServerResponse)
        }
        let p = x.meta.regularMarketPrice
        let b = x.meta.chartPreviousClose ?? p
        return Quote(
            symbol: s, name: x.meta.shortName ?? s, price: p, change: b > 0 ? (p - b) / b : 0, currency: x.meta.currency ?? "",
            line: x.indicators.quote.first?.close?.compactMap { $0 } ?? [])
    }
}
