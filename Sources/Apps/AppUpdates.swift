import SwiftUI

struct AppUpdate: Identifiable, Equatable {
    var id: String { path }
    let path: String, name: String, have: String, new: String
    var store: URL?
}

enum AppUpdates {
    static func newer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending && a.first?.isNumber == true
    }
    /// The newest version in a Sparkle feed that isn't a beta channel.
    static func latest(_ xml: Data) -> (build: String, short: String)? {
        final class P: NSObject, XMLParserDelegate {
            var items: [[String: String]] = [], cur: [String: String]?, text = ""
            func parser(
                _ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]
            ) {
                text = ""
                if e == "item" { cur = [:] }
                if e == "enclosure" {
                    for k in ["sparkle:version", "sparkle:shortVersionString"] { if let v = a[k], cur?[k] == nil { cur?[k] = v } }
                }
            }
            func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
            func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
                if ["sparkle:version", "sparkle:shortVersionString", "sparkle:channel"].contains(e) {
                    cur?[e] = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if e == "item", let c = cur {
                    items.append(c)
                    cur = nil
                }
            }
        }
        let d = P()
        let p = XMLParser(data: xml)
        p.shouldResolveExternalEntities = false
        p.delegate = d
        _ = p.parse()
        let v = d.items.filter { $0["sparkle:channel"] == nil }.compactMap { i in
            i["sparkle:version"].map { ($0, i["sparkle:shortVersionString"] ?? $0) }
        }
        return v.max { newer($1.0, than: $0.0) }.map { (build: $0.0, short: $0.1) }
    }
    static func check() async -> [AppUpdate] {
        let s = URLSession(
            configuration: {
                let c = URLSessionConfiguration.ephemeral
                c.timeoutIntervalForRequest = 8
                return c
            }())
        return await withTaskGroup(of: AppUpdate?.self) { g in
            for a in Uninstall.installed() {
                g.addTask {
                    guard let i = Bundle(url: a.url)?.infoDictionary, let have = i["CFBundleShortVersionString"] as? String else {
                        return nil
                    }
                    if FileManager.default.fileExists(atPath: a.url.appendingPathComponent("Contents/_MASReceipt/receipt").path) {
                        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
                        c.queryItems = [
                            .init(name: "bundleId", value: a.bundle),
                            .init(name: "country", value: Locale.current.region?.identifier ?? "US"),
                            .init(name: "entity", value: "macSoftware"),
                        ]
                        guard let (d, _) = try? await s.data(from: c.url!),
                            let r = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["results"] as? [[String: Any]],
                            let v = r.first?["version"] as? String, newer(v, than: have)
                        else { return nil }
                        return AppUpdate(
                            path: a.url.path, name: a.name, have: have, new: v,
                            store: (r[0]["trackId"] as? Int).flatMap { URL(string: "macappstore://apps.apple.com/app/id\($0)") })
                    }
                    guard let f = i["SUFeedURL"] as? String, let u = URL(string: f), u.scheme == "https",
                        let (d, _) = try? await s.data(from: u), let l = latest(d), let b = i["CFBundleVersion"] as? String,
                        newer(l.build, than: b)
                    else { return nil }
                    return AppUpdate(path: a.url.path, name: a.name, have: have, new: l.short)
                }
            }
            var all: [AppUpdate] = []
            for await u in g { if let u { all.append(u) } }
            return all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

struct UpdatesTab: View {
    let act: (IslandController.Act) -> Void
    @State private var found: [AppUpdate]?
    @State private var busy = false
    var body: some View {
        if let f = found, !f.isEmpty {
            Rows {
                ForEach(f) { u in
                    Row(height: 48) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(u.name).fontWeight(.semibold)
                            Text("\(u.have) to \(u.new)").font(.system(size: 12)).foregroundStyle(Look.dim)
                        }.lineLimit(1)
                        Spacer()
                        Pill(u.store == nil ? "Open App" : "App Store") {
                            act(.close)
                            if let s = u.store {
                                NSWorkspace.shared.open(s)
                            } else {
                                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: u.path), configuration: .init())
                            }
                        }
                    }
                }
            }
        } else if busy {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Checking").font(.system(size: 12)).foregroundStyle(Look.dim)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Empty(
                symbol: found == nil ? "arrow.down.app" : "checkmark.circle",
                title: found == nil ? "See which apps have updates" : "No updates found",
                detail: "Asks the App Store, and each app’s own update address. Some apps don’t publish one.", button: "Check Now"
            ) {
                busy = true
                Task {
                    let f = await AppUpdates.check()
                    found = f
                    busy = false
                }
            }
        }
    }
}
