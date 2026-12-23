import Combine
import SwiftUI

/// Apple lets only paying developers use Shazam directly, but its Shortcuts app has the same thing for everyone.
@MainActor
final class SongFinder: ObservableObject {
    static let shared = SongFinder()
    static let name = "Name That Song"
    @Published private(set) var busy = false
    nonisolated static func recipe() -> Data? {
        let a = "5D7F0B1C-3B0E-4C55-9E43-6B1B6B3E0A01"
        let b = "5D7F0B1C-3B0E-4C55-9E43-6B1B6B3E0A02"
        func from(_ id: String, _ n: String, _ p: String? = nil) -> [String: Any] {
            var d: [String: Any] = ["Type": "ActionOutput", "OutputUUID": id, "OutputName": n]
            if let p { d["Aggrandizements"] = [["Type": "WFPropertyVariableAggrandizement", "PropertyName": p]] }
            return d
        }
        func text(_ s: String, _ v: [String: Any]) -> [String: Any] {
            ["WFSerializationType": "WFTextTokenString", "Value": ["string": s, "attachmentsByRange": v] as [String: Any]]
        }
        let steps: [[String: Any]] = [
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.shazamMedia",
                "WFWorkflowActionParameters": [
                    "UUID": a, "WFShazamMediaActionShowWhenRun": false, "WFShazamMediaActionErrorIfNotRecognized": false,
                ] as [String: Any],
            ],
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.gettext",
                "WFWorkflowActionParameters": [
                    "UUID": b,
                    "WFTextActionText": text(
                        "\u{FFFC}\n\u{FFFC}\n\u{FFFC}",
                        [
                            "{0, 1}": from(a, "Shazam Media", "Title"), "{2, 1}": from(a, "Shazam Media", "Artist"),
                            "{4, 1}": from(a, "Shazam Media"),
                        ]),
                ] as [String: Any],
            ],
            [
                "WFWorkflowActionIdentifier": "is.workflow.actions.output",
                "WFWorkflowActionParameters": ["WFOutput": text("\u{FFFC}", ["{0, 1}": from(b, "Text")])],
            ],
        ]
        return try? PropertyListSerialization.data(
            fromPropertyList: [
                "WFWorkflowActions": steps, "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
                "WFWorkflowClientVersion": "2700",
                "WFWorkflowIcon": ["WFWorkflowIconStartColor": 4282601983, "WFWorkflowIconGlyphNumber": 59511],
                "WFWorkflowTypes": [String](), "WFWorkflowInputContentItemClasses": [String](), "WFWorkflowImportQuestions": [String](),
            ] as [String: Any], format: .binary, options: 0)
    }
    /// The shortcut writes the title, then the artist.
    nonisolated static func parse(_ s: String) -> (title: String, artist: String)? {
        let l = s.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return l.first.map { ($0, l.count > 1 ? l[1] : "") }
    }
    static func ready() async -> Bool { await Shell.run("/usr/bin/shortcuts", ["list"]).out.split(separator: "\n").contains { $0 == name } }
    /// Signed on this Mac, then opened, so Shortcuts asks before adding it.
    func setUp() async {
        let d = Files.dir.appendingPathComponent("Shortcut")
        let raw = d.appendingPathComponent("raw.shortcut")
        let out = d.appendingPathComponent(Self.name + ".shortcut")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try? Self.recipe()?.write(to: raw)
        guard await Shell.run("/usr/bin/shortcuts", ["sign", "-m", "people-who-know-me", "-i", raw.path, "-o", out.path]).code == 0 else {
            return Islands.shared.show(
                Toast(
                    symbol: "exclamationmark.triangle.fill", title: "Shortcuts couldn’t prepare it",
                    detail: "Sign in to iCloud and try again", color: .orange), for: 5)
        }
        try? FileManager.default.removeItem(at: raw)
        NSWorkspace.shared.open(out)
        Islands.shared.show(
            Toast(symbol: "waveform", title: "Click Add Shortcut", detail: "Then ask \(appName) for the song again"), for: 8)
    }
    func find() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard await Self.ready() else { return await setUp() }
            Islands.shared.show(Toast(symbol: "waveform", title: "Listening…"), for: 15)
            let r = await Shell.run("/usr/bin/shortcuts", ["run", Self.name, "--output-type", "public.utf8-plain-text"])
            guard let s = Self.parse(r.out) else {
                return Islands.shared.show(
                    Toast(symbol: "waveform", title: "No song recognized", detail: "Move closer to the sound and try again"), for: 4)
            }
            Islands.shared.show(
                Toast(
                    symbol: "music.note", title: s.title, detail: s.artist, color: Look.accent,
                    choices: [
                        Choice(title: "Copy") {
                            let b = NSPasteboard.general
                            b.clearContents()
                            b.setString([s.title, s.artist].filter { !$0.isEmpty }.joined(separator: ", "), forType: .string)
                        }
                    ]), for: 12)
        }
    }
}
