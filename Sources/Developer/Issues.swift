import SwiftUI

struct Issue: Identifiable, Equatable { let id: String, title: String, place: String, url: URL }

/// Where issues come from. Each uses a key the person makes, kept in the keychain.
enum Tracker: String, CaseIterable, Identifiable {
    case github, linear, plane
    var id: String { rawValue }
    var label: String { self == .github ? "GitHub" : self == .linear ? "Linear" : "Plane" }
    var ready: Bool { Vault.has(rawValue) }
    var page: URL {
        URL(
            string: self == .github
                ? "https://github.com/settings/personal-access-tokens/new"
                : self == .linear ? "https://linear.app/settings/account/security" : "https://app.plane.so")!
    }
    var help: String {
        switch self {
        case .github: return "Make a token on GitHub that can only read issues, and paste it here."
        case .linear: return "Make a personal API key in Linear, under Security & access, and paste it here."
        case .plane:
            return
                "Make a personal access token in Plane’s profile settings. Paste it here after your workspace’s name, as in my-team plane_api_…"
        }
    }
    /// Plane needs to know the workspace too, so both are typed together.
    static func plane(_ s: String) -> (space: String, key: String)? {
        let p = s.split(whereSeparator: \.isWhitespace).map(String.init)
        guard p.count == 2, !p[1].isEmpty else { return nil }
        let w = p[0].split(separator: "/").last.map(String.init) ?? ""
        guard w.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        return (w, p[1])
    }
    func accepts(_ s: String) -> Bool { self == .plane ? Self.plane(s) != nil : !s.contains(where: \.isWhitespace) }
}

enum Issues {
    static func parse(_ d: Data) -> [Issue]? { (try? JSONSerialization.jsonObject(with: d)).flatMap(github) }
    static func github(_ j: Any) -> [Issue]? {
        (j as? [[String: Any]])?.compactMap { i in
            guard let id = i["id"] as? Int, let t = i["title"] as? String, let n = i["number"] as? Int,
                let u = link(i["html_url"], "github.com")
            else { return nil }
            return Issue(
                id: "\(id)", title: t, place: "\((i["repository"] as? [String: Any])?["full_name"] as? String ?? "GitHub") \(n)", url: u)
        }
    }
    private static func link(_ s: Any?, _ host: String) -> URL? {
        (s as? String).flatMap { URL(string: $0) }.flatMap { $0.scheme == "https" && $0.host == host ? $0 : nil }
    }
    static let linearQuery =
        "{ viewer { assignedIssues(first: 50, filter: { state: { type: { nin: [\"completed\", \"canceled\"] } } }) { nodes { id identifier title url } } } }"
    static func linear(_ j: Any) -> [Issue]? {
        let v = ((j as? [String: Any])?["data"] as? [String: Any])?["viewer"] as? [String: Any]
        return ((v?["assignedIssues"] as? [String: Any])?["nodes"] as? [[String: Any]])?.compactMap { i in
            guard let id = i["id"] as? String, let t = i["title"] as? String, let u = link(i["url"], "linear.app") else { return nil }
            return Issue(id: id, title: t, place: i["identifier"] as? String ?? "Linear", url: u)
        }
    }
    static func plane(_ j: Any, space: String) -> [Issue]? {
        ((j as? [String: Any])?["data"] as? [[String: Any]])?.compactMap { i in
            guard let id = i["id"] as? String, let t = i["name"] as? String, let n = i["identifier"] as? String,
                n.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
                let u = URL(string: "https://app.plane.so/\(space)/browse/\(n)/")
            else { return nil }
            return Issue(id: id, title: t, place: n, url: u)
        }
    }
    static func load(_ t: Tracker, _ key: String) async -> (issues: [Issue]?, code: Int) {
        switch t {
        case .github:
            let r = await Web.json(
                "https://api.github.com/issues", [("filter", "assigned"), ("state", "open"), ("per_page", "50")],
                headers: ["Authorization": "Bearer \(key)", "Accept": "application/vnd.github+json", "User-Agent": appName])
            return (r.json.flatMap(github), r.code)
        case .linear:
            let r = await Web.json("https://api.linear.app/graphql", headers: ["Authorization": key], body: ["query": linearQuery])
            return (r.json.flatMap(linear), r.code)
        case .plane:
            guard let p = Tracker.plane(key) else { return (nil, 401) }
            let h = ["X-Api-Key": p.key]
            let base = "https://api.plane.so/api/v2/"
            let me = await Web.json(base + "users/me/", headers: h)
            guard let id = (me.json as? [String: Any])?["id"] as? String else { return (nil, me.code == 200 ? 0 : me.code) }
            let l = await Web.json(base + "workspaces/\(p.space)/projects/", [("per_page", "50")], headers: h)
            guard let ps = (l.json as? [String: Any])?["data"] as? [[String: Any]] else { return (nil, l.code == 200 ? 0 : l.code) }
            var out: [Issue] = []
            for x in ps.compactMap({ $0["id"] as? String }).prefix(20) where UUID(uuidString: x) != nil {
                let r = await Web.json(
                    base + "workspaces/\(p.space)/projects/\(x)/work-items/",
                    [("assignee_id", id), ("state_group__in", "backlog,unstarted,started"), ("per_page", "50")], headers: h)
                guard let i = r.json.flatMap({ plane($0, space: p.space) }) else { return (nil, r.code == 200 ? 0 : r.code) }
                out += i
            }
            return (out, 200)
        }
    }
}

struct IssuesTab: View {
    @AppStorage("tracker") private var name = "github"
    @State private var items: [Issue]?
    @State private var note = ""
    @State private var tick = 0
    private var t: Tracker { Tracker(rawValue: name) ?? .github }
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Tracker.allCases) { x in
                    OptionPill(x.label, on: t == x) {
                        items = nil
                        note = ""
                        name = x.rawValue
                    }
                }
                Spacer()
                if t.ready {
                    Pill("Disconnect") {
                        Vault.remove(name)
                        items = nil
                        tick += 1
                    }
                }
            }
            if !t.ready {
                Empty(
                    symbol: "smallcircle.filled.circle", title: "Your \(t.label) issues",
                    detail: note.isEmpty ? t.help + " It’s kept in your keychain and sent only to \(t.label)." : note,
                    button: "Open \(t.label)"
                ) { NSWorkspace.shared.open(t.page) }
                KeyField(prompt: t == .plane ? "Workspace, a space, then the token" : "Paste the key") { k in
                    if t.accepts(k), Vault.set(name, Data(k.utf8)) {
                        note = ""
                        tick += 1
                    } else {
                        note = t == .plane ? "Type the workspace’s name, a space, then the token." : "That doesn’t look like a key."
                    }
                }
            } else if let i = items {
                if i.isEmpty {
                    Empty(symbol: "checkmark.circle", title: "Nothing is assigned to you")
                } else {
                    Rows {
                        ForEach(i) { i in
                            Row(action: { NSWorkspace.shared.open(i.url) }, height: 48) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(i.title).fontWeight(.medium)
                                    Text(i.place).font(.system(size: 12)).foregroundStyle(Look.dim)
                                }.lineLimit(1)
                                Spacer()
                            }
                        }
                    }
                }
            } else {
                Empty(symbol: "network", title: note.isEmpty ? "Loading" : note)
            }
        }
        .task(id: "\(name)\(tick)") {
            guard let d = Vault.get(name) else { return }
            let was = name
            let r = await Issues.load(t, String(decoding: d, as: UTF8.self))
            guard name == was, !Task.isCancelled else { return }
            items = r.issues
            note = r.issues == nil ? Web.problem(r.code, t.label) ?? "\(t.label) sent something unexpected" : ""
        }
    }
}
