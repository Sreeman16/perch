import SwiftUI

/// Tells macOS to send F18 for Caps Lock, and `Keys` turns F18 into the four modifiers. Undone when switched off or when Perch quits.
@MainActor
enum Hyper {
    private static let caps = 0x7_0000_0039, f18 = 0x7_0000_006D
    private(set) static var on = false
    static func update() { set(Prefs.hyper && Access.accessibility) }  // without Accessibility the key would do nothing at all
    static func stop() { set(false) }
    private static func set(_ want: Bool) {
        guard want != on else { return }
        on = want
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--get", "UserKeyMapping"]
        let o = Pipe()
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let old = parse(String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
        p.waitUntilExit()
        let s = Process()
        s.executableURL = p.executableURL
        s.arguments = ["property", "--set", json(change(old, on: want))]
        s.standardOutput = FileHandle.nullDevice
        s.standardError = FileHandle.nullDevice
        try? s.run()
        s.waitUntilExit()
    }
    /// Other remapped keys are kept.
    nonisolated static func change(_ m: [[Int]], on: Bool) -> [[Int]] {
        m.filter { $0 != [0x7_0000_0039, 0x7_0000_006D] } + (on ? [[0x7_0000_0039, 0x7_0000_006D]] : [])
    }
    nonisolated static func parse(_ s: String) -> [[Int]] {
        // hidutil answers once for every device, so the same pair comes back many times.
        s.components(separatedBy: "}").reduce(into: [[Int]]()) { all, b in
            func n(_ k: String) -> Int? {
                b.range(of: k + "\"? = ", options: .regularExpression).flatMap { Int(b[$0.upperBound...].prefix { $0.isNumber }) }
            }
            guard let a = n("HIDKeyboardModifierMappingSrc"), let c = n("HIDKeyboardModifierMappingDst"), !all.contains([a, c]) else {
                return
            }
            all.append([a, c])
        }
    }
    nonisolated static func json(_ m: [[Int]]) -> String {
        "{\"UserKeyMapping\":["
            + m.map { "{\"HIDKeyboardModifierMappingSrc\":\($0[0]),\"HIDKeyboardModifierMappingDst\":\($0[1])}" }.joined(separator: ",")
            + "]}"
    }
}
