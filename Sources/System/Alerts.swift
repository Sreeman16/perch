import SwiftUI

/// Shows other apps' notifications and calls in the notch, by reading the banners macOS puts on screen.
/// Needs Accessibility. The list is kept in memory only and is gone when Perch quits.
@MainActor
final class Alerts: ObservableObject {
    static let shared = Alerts()
    struct Banner: Equatable {
        var app: String, title: String, body: String, buttons: [String] = []
        var call: Bool { ["FaceTime", "Phone"].contains(app) || buttons.contains { Alerts.answers.contains($0) } }
    }
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let banner: Banner
        let at: Date
    }
    @Published private(set) var items: [Item] = []
    nonisolated static let answers: Set<String> = ["Accept", "Answer", "Join"]
    nonisolated static let refusals: Set<String> = ["Decline", "Reject", "Ignore"]

    private var observer: AXObserver?
    private var center: AXUIElement?
    private var pid: pid_t = 0
    private var scanning: Timer?
    private var seen: [(AXUIElement, Banner)] = []
    private var quiet = 0

    /// Starts or stops to match the settings. Safe to call often: it also reconnects when Notification Center restarts.
    func update() {
        let now =
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier ?? 0
        let want = Prefs.mirrorAlerts && Access.accessibility && now != 0
        if want, observer != nil, pid == now { return }
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes) }
        observer = nil
        center = nil
        scanning?.invalidate()
        scanning = nil
        seen = []
        guard want else { return }
        var o: AXObserver?
        guard AXObserverCreate(now, { _, _, _, _ in MainActor.assumeIsolated { Alerts.shared.look() } }, &o) == .success, let o else {
            return
        }
        let e = AXUIElementCreateApplication(now)
        AXUIElementSetMessagingTimeout(e, 0.4)
        guard AXObserverAddNotification(o, e, kAXWindowCreatedNotification as CFString, nil) == .success else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        observer = o
        center = e
        pid = now
    }

    /// Several banners can share one window, so keep looking until they have all gone.
    private func look() {
        quiet = 0
        guard scanning == nil else { return }
        let t = Timer(timeInterval: 0.35, repeats: true) { _ in MainActor.assumeIsolated { Alerts.shared.scan() } }
        RunLoop.main.add(t, forMode: .common)
        scanning = t
    }
    private func scan() {
        guard let c = center else { return }
        let found = Self.children(c, kAXWindowsAttribute).flatMap { Self.banners($0, 0) }
        seen.removeAll { s in !found.contains { CFEqual($0.0, s.0) } }
        quiet = found.isEmpty ? quiet + 1 : 0
        if quiet > 3 {
            scanning?.invalidate()
            scanning = nil
            return
        }
        for (e, b) in found where !seen.contains(where: { CFEqual($0.0, e) && $0.1 == b }) {
            seen.removeAll { CFEqual($0.0, e) }
            seen.append((e, b))
            arrived(b, e)
        }
    }
    private func arrived(_ b: Banner, _ e: AXUIElement) {
        guard b.app != appName else { return }
        items.insert(Item(banner: b, at: Date()), at: 0)
        items = Array(items.prefix(40))
        Islands.shared.show(
            Self.toast(b) { [weak self] name in
                if let name { self?.press(name, in: e) } else { AXUIElementPerformAction(e, kAXPressAction as CFString) }
            }, for: b.call ? 25 : 5)
    }
    static func toast(_ b: Banner, _ act: @escaping @MainActor (String?) -> Void) -> Toast {
        var t = Toast(
            symbol: symbol(b), title: b.title.isEmpty ? b.app : b.title,
            detail: b.body.isEmpty ? b.app : b.body.replacingOccurrences(of: "\n", with: " "), color: b.call ? .green : .white)
        t.tap = Choice(title: "Open") { act(nil) }
        if b.call {
            t.choices = b.buttons.filter { answers.contains($0) || refusals.contains($0) }.prefix(2).map { n in Choice(title: n) { act(n) }
            }
        }
        return t
    }
    static func symbol(_ b: Banner) -> String {
        if b.call { return "phone.fill" }
        return [
            "Messages": "message.fill", "Mail": "envelope.fill", "WhatsApp": "message.fill", "Slack": "number", "Calendar": "calendar",
            "Reminders": "checklist",
        ][b.app] ?? "bell.fill"
    }
    func clear() { items = [] }

    // MARK: reading

    private static func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
        var r: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &r) == .success ? r : nil
    }
    private static func text(_ e: AXUIElement, _ k: String) -> String { attr(e, k) as? String ?? "" }
    private static func children(_ e: AXUIElement, _ k: String = kAXChildrenAttribute) -> [AXUIElement] {
        attr(e, k) as? [AXUIElement] ?? []
    }

    private static func banners(_ e: AXUIElement, _ depth: Int) -> [(AXUIElement, Banner)] {
        if ["AXNotificationCenterBanner", "AXNotificationCenterAlert"].contains(text(e, kAXSubroleAttribute)) {
            var lines: [(String, String)] = []
            var buttons: [String] = []
            func walk(_ x: AXUIElement, _ d: Int) {
                let role = text(x, kAXRoleAttribute)
                if role == kAXStaticTextRole { lines.append((text(x, kAXIdentifierAttribute), text(x, kAXValueAttribute))) }
                if role == kAXButtonRole {
                    let t = text(x, kAXTitleAttribute)
                    buttons.append(t.isEmpty ? text(x, kAXDescriptionAttribute) : t)
                }
                if d < 8 { children(x).forEach { walk($0, d + 1) } }
            }
            walk(e, 0)
            return parse(description: text(e, kAXDescriptionAttribute), lines: lines, buttons: buttons).map { [(e, $0)] } ?? []
        }
        return depth < 10 ? children(e).flatMap { banners($0, depth + 1) } : []
    }
    /// macOS describes a banner as "App, Title, Message" and marks each line with its role.
    nonisolated static func parse(description: String, lines: [(String, String)], buttons: [String]) -> Banner? {
        let l = lines.map { ($0.0, $0.1.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.1.isEmpty }
        guard !l.isEmpty else { return nil }
        let title = l.first { $0.0 == "title" }?.1 ?? l[0].1
        let sub = l.first { $0.0 == "subtitle" }?.1
        let body = l.first { $0.0 == "body" }?.1 ?? l.dropFirst().last { $0.1 != title && $0.1 != sub }?.1 ?? ""
        let app = description.range(of: ", ").map { String(description[..<$0.lowerBound]) } ?? description
        return Banner(
            app: app.isEmpty ? "Notification" : app, title: title,
            body: [sub, body.isEmpty ? nil : body].compactMap { $0 }.joined(separator: ": "), buttons: buttons.filter { !$0.isEmpty })
    }
    private func press(_ name: String, in e: AXUIElement) {
        func find(_ x: AXUIElement, _ d: Int) -> AXUIElement? {
            if Self.text(x, kAXRoleAttribute) == kAXButtonRole,
                Self.text(x, kAXTitleAttribute) == name || Self.text(x, kAXDescriptionAttribute) == name
            {
                return x
            }
            guard d < 8 else { return nil }
            for c in Self.children(x) { if let f = find(c, d + 1) { return f } }
            return nil
        }
        if let b = find(e, 0) { AXUIElementPerformAction(b, kAXPressAction as CFString) } else { NSSound.beep() }
    }
    /// Only the tests use this.
    func fill(_ b: [Banner]) { items = b.enumerated().map { Item(banner: $1, at: Date().addingTimeInterval(Double(-$0) * 400)) } }
}

struct AlertsTab: View {
    @ObservedObject private var alerts = Alerts.shared
    @AppStorage("mirrorAlerts") private var on = true
    @State private var allowed = Access.accessibility
    var body: some View {
        if !on {
            Empty(
                symbol: "bell.slash", title: "Messages are off", detail: "Turn them on to see notifications and calls in the notch.",
                button: "Turn On"
            ) {
                on = true
                alerts.update()
            }
        } else if !allowed && alerts.items.isEmpty {
            Empty(
                symbol: "bell.badge", title: "Messages and calls in the notch",
                detail: "Allow Accessibility so \(appName) can read the notifications macOS shows. They stay on this Mac.",
                button: "Allow Accessibility"
            ) { Access.askAccessibility() }
        } else if alerts.items.isEmpty {
            Empty(symbol: "bell", title: "Nothing new", detail: "Notifications show here until you quit \(appName).")
        } else {
            VStack(spacing: 8) {
                Rows {
                    ForEach(alerts.items) { i in
                        Row(height: 48) {
                            Image(systemName: Alerts.symbol(i.banner)).font(.system(size: 14)).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.banner.title).fontWeight(.semibold).lineLimit(1)
                                Text(i.banner.body.isEmpty ? i.banner.app : i.banner.body).font(.system(size: 12)).foregroundStyle(Look.dim)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Text(i.at, style: .time).font(.system(size: 12)).foregroundStyle(Look.dim)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Pill("Clear") { alerts.clear() }
                }
            }
        }
    }
}
