import SwiftUI

@MainActor
final class Sales: ObservableObject {
    struct Sale: Equatable, Identifiable { let id: String, title: String, amount: Int, currency: String, date: Date }
    enum Shop: String, CaseIterable, Identifiable {
        case stripe, gumroad, lemon
        var id: String { rawValue }
        var label: String { ["stripe": "Stripe", "gumroad": "Gumroad", "lemon": "Lemon Squeezy"][rawValue]! }
        var help: String {
            [
                "stripe": "Make a restricted key that can only read Charges. It starts with rk_.",
                "gumroad": "Make an application under Settings, Advanced, and copy its access token.",
                "lemon": "Make an API key under Settings, API.",
            ][rawValue]!
        }
        var page: URL {
            URL(
                string: [
                    "stripe": "https://dashboard.stripe.com/apikeys/create", "gumroad": "https://gumroad.com/settings/advanced",
                    "lemon": "https://app.lemonsqueezy.com/settings/api",
                ][rawValue]!)!
        }
    }
    static let shared = Sales()
    @Published private(set) var today: [Sale] = []
    @Published private(set) var note: String?
    @Published private(set) var shops: [Shop] = Shop.allCases.filter { Vault.has("sales-" + $0.rawValue) }
    @Published private(set) var loaded = false
    private var known: Set<String>?, timer: Timer?, day = Date()

    // Amounts arrive in the smallest unit. Stripe still counts ISK and UGX in hundredths.
    nonisolated static let whole: Set<String> = [
        "BIF", "CLP", "DJF", "GNF", "JPY", "KMF", "KRW", "MGA", "PYG", "RWF", "VND", "VUV", "XAF", "XOF", "XPF",
    ]
    nonisolated static func value(_ a: Int, _ c: String) -> Double { Double(a) / (whole.contains(c) ? 1 : 100) }
    nonisolated static func money(_ a: Int, _ c: String) -> String {
        value(a, c).formatted(.currency(code: c).precision(.fractionLength(whole.contains(c) || a % 100 == 0 ? 0 : 2)))
    }
    /// The total in the currency most sales came in.
    nonisolated static func total(_ s: [Sale]) -> (amount: Int, currency: String)? {
        let g = Dictionary(grouping: s, by: \.currency)
        guard let c = g.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) })?.key else { return nil }
        return (g[c]!.reduce(0) { $0 + $1.amount }, c)
    }
    private nonisolated static func time(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: s.replacingOccurrences(of: "\\.([0-9]{3})[0-9]*", with: ".$1", options: .regularExpression))
    }
    /// Reads one page. `next` is what to ask for next, or nil at the end.
    nonisolated static func parse(_ shop: Shop, _ j: Any?, since: Date) -> (sales: [Sale], next: String?)? {
        guard let j = j as? [String: Any] else { return nil }
        switch shop {
        case .stripe:
            guard let d = j["data"] as? [[String: Any]] else { return nil }
            let s = d.compactMap { x -> Sale? in
                guard x["paid"] as? Bool == true, x["status"] as? String == "succeeded", let id = x["id"] as? String,
                    let a = x["amount"] as? Int, let c = x["currency"] as? String, let t = (x["created"] as? NSNumber)?.doubleValue,
                    a > x["amount_refunded"] as? Int ?? 0
                else { return nil }
                return Sale(
                    id: id, title: x["description"] as? String ?? "Payment", amount: a - (x["amount_refunded"] as? Int ?? 0),
                    currency: c.uppercased(), date: Date(timeIntervalSince1970: t))
            }
            return (s.filter { $0.date >= since }, j["has_more"] as? Bool == true ? d.last?["id"] as? String : nil)
        case .gumroad:
            guard let d = j["sales"] as? [[String: Any]] else { return nil }
            let s = d.compactMap { x -> Sale? in
                guard x["refunded"] as? Bool != true, x["chargedback"] as? Bool != true, let id = x["id"] as? String,
                    let a = x["price"] as? Int, a > 0, let t = time(x["created_at"])
                else { return nil }
                return Sale(
                    id: id, title: x["product_name"] as? String ?? "Sale", amount: a,
                    currency: (x["currency"] as? String ?? "usd").uppercased(), date: t)
            }
            return (s.filter { $0.date >= since }, j["next_page_key"] as? String)
        case .lemon:
            guard let d = j["data"] as? [[String: Any]] else { return nil }
            var older = false
            let s = d.compactMap { x -> Sale? in
                guard let id = x["id"] as? String, let a = x["attributes"] as? [String: Any], let t = time(a["created_at"]) else {
                    return nil
                }
                if t < since {
                    older = true
                    return nil
                }  // newest come first
                guard a["status"] as? String == "paid", a["refunded"] as? Bool != true, let n = a["total"] as? Int, n > 0 else {
                    return nil
                }
                return Sale(
                    id: "ls" + id, title: (a["first_order_item"] as? [String: Any])?["product_name"] as? String ?? "Order", amount: n,
                    currency: (a["currency"] as? String ?? "USD").uppercased(), date: t)
            }
            let p = (j["meta"] as? [String: Any])?["page"] as? [String: Any]
            let n = p?["currentPage"] as? Int ?? 1
            return (s, !older && n < p?["lastPage"] as? Int ?? 1 ? "\(n + 1)" : nil)
        }
    }
    private nonisolated static func fetch(_ shop: Shop, _ key: String, since: Date) async -> (sales: [Sale]?, problem: String?) {
        var out: [Sale] = []
        var next: String?
        for _ in 0..<20 {
            let r: (code: Int, json: Any?)
            switch shop {
            case .stripe:
                r = await Web.json(
                    "https://api.stripe.com/v1/charges",
                    [("limit", "100"), ("created[gte]", "\(Int(since.timeIntervalSince1970))")]
                        + (next.map { [("starting_after", $0)] } ?? []),
                    headers: ["Authorization": "Basic " + Data("\(key):".utf8).base64EncodedString()])
            case .gumroad:
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = .gmt
                f.dateFormat = "yyyy-MM-dd"
                r = await Web.json(
                    "https://api.gumroad.com/v2/sales",
                    [("access_token", key), ("after", f.string(from: since.addingTimeInterval(-86400 * 2)))]
                        + (next.map { [("page_key", $0)] } ?? []))
            case .lemon:
                r = await Web.json(
                    "https://api.lemonsqueezy.com/v1/orders", next.map { [("page[number]", $0)] } ?? [],
                    headers: ["Accept": "application/vnd.api+json", "Authorization": "Bearer \(key)"])
            }
            if let p = Web.problem(r.code, shop.label) { return (nil, p) }
            guard let p = parse(shop, r.json, since: since) else { return (nil, "\(shop.label) answered with something unexpected") }
            out += p.sales
            next = p.next
            if next == nil { break }
        }
        return (out, nil)
    }
    func update() {
        timer?.invalidate()
        timer = nil
        guard !shops.isEmpty else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in MainActor.assumeIsolated { Sales.shared.refresh() } }
        timer?.tolerance = 30
    }
    func connect(_ s: Shop, _ k: String) {
        // A full secret key could move money, so only one limited to reading is accepted.
        if s == .stripe, !k.hasPrefix("rk_") {
            note = "Use a restricted key, which starts with rk_. A full key can do far more than read sales."
            return
        }
        guard Vault.set("sales-" + s.rawValue, Data(k.utf8)) else { return NSSound.beep() }
        note = nil
        if !shops.contains(s) { shops.append(s) }
        known = nil
        update()
    }
    func forget(_ s: Shop) {
        Vault.remove("sales-" + s.rawValue)
        shops.removeAll { $0 == s }
        today = []
        known = nil
        note = nil
        update()
    }
    func refresh() {
        let since = Calendar.current.startOfDay(for: Date())
        let list = shops
        Task { @MainActor in
            var all: [Sale] = []
            var bad: String?
            for s in list {
                guard let k = Vault.get("sales-" + s.rawValue) else { continue }
                let r = await Self.fetch(s, String(decoding: k, as: UTF8.self), since: since)
                all += r.sales ?? []
                bad = bad ?? r.problem
            }
            guard list == shops else { return }
            note = bad
            loaded = true
            if bad == nil { take(all) }
        }
    }
    /// Says each order once. Nothing is said for those that were already there at the start.
    func take(_ s: [Sale]) {
        today = s.sorted { $0.date > $1.date }
        let ids = Set(s.map(\.id))
        defer { known = (known ?? []).union(ids) }
        guard let k = known, Prefs.showOrders else { return }
        let n = today.filter { !k.contains($0.id) }
        guard let f = n.first else { return }
        Islands.shared.show(
            Toast(
                symbol: "bag.fill", title: n.count == 1 ? Self.money(f.amount, f.currency) : "\(n.count) new orders",
                detail: n.count == 1 ? f.title : Self.total(n).map { Self.money($0.amount, $0.currency) }, color: .green, tab: .sales),
            for: 5)
    }
}

struct SalesTab: View {
    @ObservedObject private var s = Sales.shared
    @AppStorage("salesGoal") private var goal = 0.0
    @State private var adding: Sales.Shop?
    var body: some View {
        if let a = adding ?? (s.shops.isEmpty ? .stripe : nil) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(Sales.Shop.allCases) { x in OptionPill(x.label, on: a == x) { adding = x } }
                    Spacer()
                    if !s.shops.isEmpty { Pill("Cancel") { adding = nil } }
                }
                Empty(
                    symbol: "bag.fill", title: "Today’s sales from \(a.label)",
                    detail: s.note ?? a.help + " It’s kept in your keychain and sent only to \(a.label).", button: "Open \(a.label)"
                ) { NSWorkspace.shared.open(a.page) }
                KeyField(prompt: "Paste the key") {
                    s.connect(a, $0)
                    if s.note == nil { adding = nil }
                }
            }
        } else {
            let t = Sales.total(s.today)
            HStack(spacing: 8) {
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Today").font(.system(size: 13, weight: .semibold))
                        Text(t.map { Sales.money($0.amount, $0.currency) } ?? "0").font(.system(size: 34, weight: .semibold))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                        Text(s.note ?? "\(s.today.count) \(s.today.count == 1 ? "order" : "orders")").font(.system(size: 12))
                            .foregroundStyle(s.note == nil ? Look.dim : .orange)
                        if goal > 0, let t {
                            let v = Sales.value(t.amount, t.currency) / goal
                            Capsule().fill(Look.raised).frame(height: 6).overlay(alignment: .leading) {
                                GeometryReader { g in
                                    Capsule().fill(v >= 1 ? .green : .white).frame(width: max(6, g.size.width * min(1, v)))
                                }
                            }.padding(.top, 10)
                            Text("\(Int(v * 100))% of today’s goal").font(.system(size: 12)).foregroundStyle(Look.dim)
                        }
                        Spacer()
                        HStack {
                            ForEach(s.shops) { x in
                                Menu {
                                    Button("Disconnect \(x.label)") { s.forget(x) }
                                } label: {
                                    Text(x.label).font(.system(size: 12, weight: .semibold))
                                }.menuStyle(.button).buttonStyle(.plain).fixedSize()
                            }
                            if s.shops.count < Sales.Shop.allCases.count {
                                Round("plus", "Add a shop", side: 24) { adding = Sales.Shop.allCases.first { !s.shops.contains($0) } }
                            }
                        }
                    }
                }.frame(width: 250)
                if s.today.isEmpty {
                    Empty(symbol: "bag", title: s.loaded ? "No orders yet today" : "Checking…")
                } else {
                    Rows {
                        ForEach(s.today) { x in
                            Row {
                                Text(x.title).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(x.date, style: .time).font(.system(size: 12)).foregroundStyle(Look.dim)
                                Text(Sales.money(x.amount, x.currency)).fontWeight(.semibold).monospacedDigit()
                            }
                        }
                    }
                }
            }
        }
    }
}
