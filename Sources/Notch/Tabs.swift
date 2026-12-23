import SwiftUI

enum Tab: String, CaseIterable {
    case home, music, timer, files, clipboard, quick, tools
    case calendar, reminders, todo, routine, medicine, notes, calculator, emoji, translate, ask, web, launcher, shortcuts, terminal,
        snippets, windows, stocks,
        usage, activity, devices, mirror, prompter, alerts, mixer, uninstall, power, nearby, widgets, message, licenses, issues, ports,
        updates, house, world, sales, displays, listening
    static let usual: [Tab] = [.music, .timer, .files, .clipboard, .quick]
    /// The five in the middle can be chosen in Settings.
    static var header: [Tab] {
        let own = (0..<5).map { i in Prefs.d.string(forKey: "tab\(i)").map { Tab(rawValue: $0) } ?? usual[i] }.compactMap { $0 }.filter {
            $0 != .home && $0 != .tools
        }
        return [.home] + own.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } + [.tools]
    }
    static var more: [Tab] {
        let h = header
        return allCases.filter { !h.contains($0) }
    }
    var symbol: String {
        [
            "home": "house.fill", "music": "music.note", "timer": "timer", "files": "tray.full.fill", "clipboard": "list.clipboard.fill",
            "quick": "switch.2", "tools": "square.grid.2x2.fill",
            "house": "homekit", "world": "globe.americas.fill", "sales": "bag.fill", "displays": "display", "listening": "music.note.list",
            "calendar": "calendar", "reminders": "checklist", "todo": "checkmark.circle", "notes": "note.text",
            "calculator": "plus.forwardslash.minus", "emoji": "face.smiling", "translate": "character.bubble", "ask": "sparkles",
            "web": "globe", "launcher": "square.grid.3x3.fill", "shortcuts": "square.2.layers.3d", "terminal": "terminal",
            "snippets": "text.badge.plus", "windows": "rectangle.split.2x1", "stocks": "chart.line.uptrend.xyaxis",
            "usage": "gauge.with.dots.needle.67percent", "activity": "hourglass", "devices": "battery.100percent",
            "mirror": "web.camera.fill", "prompter": "text.alignleft", "alerts": "bell.fill", "mixer": "slider.horizontal.3",
            "uninstall": "trash", "power": "fanblades.fill", "nearby": "dot.radiowaves.left.and.right", "widgets": "square.on.square",
            "message": "paperplane.fill", "licenses": "key.fill", "issues": "smallcircle.filled.circle", "ports": "network",
            "updates": "arrow.down.app", "routine": "list.bullet.rectangle", "medicine": "pills.fill",
        ][rawValue]!
    }
    var label: String {
        [
            "house": "Smart Home", "world": "World Clock", "todo": "To-Do", "alerts": "Messages", "mixer": "App Volume", "power": "Power",
            "nearby": "LocalSend", "usage": "AI Usage", "activity": "Screen Time", "web": "Web Search", "ask": "Ask",
            "prompter": "Prompter", "quick": "Quick", "tools": "Tools",
        ][rawValue] ?? rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }
}
