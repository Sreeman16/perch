// Runs Perch's own code. The clipboard and settings used here are private to the test. See test.sh.
import Cocoa
import SwiftUI
import AVFoundation
import EventKit
import CoreAudio
import PDFKit
import Combine
import Network
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let group = CommandLine.arguments[2]  // one of the names in test.sh
var failures = 0
setvbuf(stdout, nil, _IOLBF, 0)
func check(_ ok: Bool, _ what: String) {
    print(ok ? "  ok   " : "  FAIL ", what)
    if !ok { failures += 1 }
}
@MainActor func spin(_ s: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
@MainActor func wait(_ s: TimeInterval = 8, _ c: () -> Bool) -> Bool {
    let e = Date().addingTimeInterval(s)
    while !c() && Date() < e { spin(0.05) }
    return c()
}
@MainActor func shot(_ w: NSWindow, _ name: String) {
    typealias F = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
        let i = unsafeBitCast(s, to: F.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue()
    else { return check(false, "capture \(name)") }
    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name + ".png"))
    print("  shot  \(name) \(i.width)x\(i.height)")
}
@MainActor func cover() -> NSImage {
    NSImage(size: NSSize(width: 600, height: 600), flipped: false) { r in
        NSGradient(colors: [
            NSColor(srgbRed: 0.98, green: 0.55, blue: 0.2, alpha: 1), NSColor(srgbRed: 0.75, green: 0.1, blue: 0.25, alpha: 1),
            NSColor(srgbRed: 0.15, green: 0.08, blue: 0.3, alpha: 1),
        ])!.draw(in: r, angle: -70)
        NSColor(srgbRed: 1, green: 0.85, blue: 0.6, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 190, y: 250, width: 220, height: 220)).fill()
        return true
    }
}

/// Answers like Todoist, on this Mac only.
final class PretendTodoist: @unchecked Sendable {
    private let l = try! NWListener(using: .tcp, on: .any), q = DispatchQueue(label: "todoist"), lock = NSLock()
    private var tasks: [[String: Any]] = [], n = 0
    private(set) var log: [String] = [], projects: [String] = []
    var fail = Set<String>()
    let today: String, tomorrow: String, minute: Int
    init(today: String, tomorrow: String, minute: Int) {
        self.today = today
        self.tomorrow = tomorrow
        self.minute = minute
        l.newConnectionHandler = { [self] c in
            c.start(queue: q)
            read(c, Data())
        }
        l.start(queue: q)
    }
    var port: UInt16 { l.port?.rawValue ?? 0 }
    func locked<T>(_ f: (inout [[String: Any]]) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return f(&tasks)
    }
    func add(_ s: String, _ date: String, repeats: Bool) -> String {
        locked { t in
            n += 1
            t.append(["id": "t\(n)", "content": s, "priority": 1, "due": ["date": date, "is_recurring": repeats] as [String: Any]])
            return "t\(n)"
        }
    }
    func due(_ id: String) -> String {
        locked { t in (t.first { $0["id"] as? String == id }?["due"] as? [String: Any])?["date"] as? String ?? "" }
    }
    private func read(_ c: NWConnection, _ d: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] x, _, end, _ in
            let d = d + (x ?? Data())
            if let r = d.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: d[..<r.lowerBound], as: UTF8.self)
                let size =
                    head.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }.flatMap {
                        Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces))
                    } ?? 0
                if d.count - r.upperBound >= size {
                    let a = answer(head, d[r.upperBound...])
                    let b = a.1.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
                    let h = "HTTP/1.1 \(a.0) X\r\nContent-Type: application/json\r\nContent-Length: \(b.count)\r\nConnection: close\r\n\r\n"
                    return c.send(content: Data(h.utf8) + b, completion: .contentProcessed { _ in c.cancel() })
                }
            }
            if end { c.cancel() } else { read(c, d) }
        }
    }
    private func answer(_ head: String, _ body: Data) -> (Int, Any?) {
        let w = head.prefix { $0 != "\r\n" }.split(separator: " ").map(String.init)
        guard head.contains("Bearer pretend") else { return (401, nil) }
        let u = URLComponents(string: w[1])!
        let path = u.path.split(separator: "/").map(String.init)
        let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        func due(_ s: String) -> [String: Any] {
            if s.contains("starting") { return ["date": tomorrow, "is_recurring": true, "string": s] }
            if let r = s.range(of: "[0-9]{4}-[0-9]{2}-[0-9]{2}", options: .regularExpression) {
                let t = s.range(of: "[0-9]{2}:[0-9]{2}", options: .regularExpression).map { "T\(s[$0]):00" } ?? ""
                return ["date": String(s[r]) + t, "is_recurring": s.hasPrefix("every"), "string": s]
            }
            let t = s.suffix(5)
            let m = Int(t.prefix(2))! * 60 + Int(t.suffix(2))!
            return ["date": (m >= minute ? today : tomorrow) + "T\(t):00", "is_recurring": true, "string": s]
        }
        return locked { t in
            log.append(w[0] + " " + u.path)
            if path[0] == "projects" {
                if w[0] == "POST" { projects.append(j["name"] as! String) }
                let all = projects.enumerated().map { ["id": "p\($0.offset)", "name": $0.element] }
                return (200, w[0] == "POST" ? all.last! as Any : ["results": all] as Any)
            }
            if path.count == 1, w[0] == "GET" {  // two pages
                let second = u.queryItems?.contains { $0.name == "cursor" } ?? false
                return (
                    200, ["results": second ? Array(t.dropFirst()) : Array(t.prefix(1)), "next_cursor": second ? NSNull() : "more" as Any]
                )
            }
            if path.count == 1 {
                if fail.contains(j["content"] as! String) { return (500, nil) }
                n += 1
                t.append([
                    "id": "t\(n)", "content": j["content"]!, "priority": 1, "project_id": j["project_id"] ?? "",
                    "due": (j["due_string"] as? String).map(due) ?? NSNull(),
                ])
                return (200, t.last!)
            }
            guard let i = t.firstIndex(where: { $0["id"] as? String == path[1] }) else { return (404, nil) }
            if w[0] == "DELETE" {
                t.remove(at: i)
                return (204, nil)
            }
            if path.count == 3 {
                var d = t[i]["due"] as! [String: Any]
                d["date"] = tomorrow + String((d["date"] as! String).dropFirst(10))
                t[i]["due"] = d
                return (204, nil)
            }
            if w[0] == "POST" {
                t[i]["content"] = j["content"]!
                t[i]["due"] = due(j["due_string"] as! String)
            }
            return (200, t[i])
        }
    }
}

@MainActor func run() {
    let h = Hub.shared
    let pb = Hub.pasteboard
    let c = h.clips
    func put(_ s: String, _ extra: String? = nil) {
        pb.clearContents()
        let i = NSPasteboardItem()
        i.setString(s, forType: .string)
        if let e = extra { i.setString("1", forType: .init(e)) }
        pb.writeObjects([i])
        c.check()
    }

    if group == "parts" {
        print("parts")
        check(
            CommandFinder.minutes(in: "timer 12") == 12 && CommandFinder.minutes(in: "1h 30m") == 90
                && CommandFinder.minutes(in: "25 min") == 25,
            "timer phrases")
        check(
            CommandFinder.minutes(in: "timer") == nil && CommandFinder.minutes(in: "1password") == nil
                && CommandFinder.minutes(in: "99999 min") == nil
                && CommandFinder.minutes(in: "7 minds") == nil, "phrases that aren't timers")
        check(
            CommandFinder.score("saf", "Safari")! > CommandFinder.score("saf", "Disk Safe")! && CommandFinder.score("xq", "Safari") == nil,
            "search order")
        check(Agenda.meetingLink("Join https://us02web.zoom.us/j/123 now")?.host == "us02web.zoom.us", "zoom link found")
        check(
            Agenda.meetingLink("https://zoom.us.evil.example/j/1 http://zoom.us/j/1 https://evilzoom.us/j/1") == nil,
            "lookalike meeting links refused")
        check(clock(65) == "1:05" && clock(3700) == "1:01:40" && clock(-3) == "0:00", "clock text")

        print("new parts")
        check(
            Calc.value("2+3*4") == 14 && Calc.value("(1+2)^2") == 9 && Calc.value("-2^2") == -4 && Calc.value("sqrt(16)+1,000") == 1004,
            "sums")
        check(
            Calc.value("80+10%") == 88 && Calc.value("20% of 80") == 16 && Calc.value("200-25%") == 150 && Calc.value("80+10*5%") == 80.5,
            "percentages")
        check(
            ["", "2+", "abc", "1/0", "((1)", "1..2", "2)", String(repeating: "(", count: 5000)].allSatisfy { Calc.value($0) == nil },
            "bad sums are refused, not crashed on")
        check(
            Links.clean("https://a.com/p?id=3&utm_source=x&fbclid=1") == "https://a.com/p?id=3"
                && Links.clean("https://a.com/?utm_medium=x") == "https://a.com/" && Links.clean("https://a.com/?q=a%26b") == nil
                && Links.clean("see https://a.com?utm_a=1") == nil, "tracking removed, other links untouched")
        let screen = NSRect(x: 1512, y: -98, width: 1920, height: 1080)
        check(
            Snap.left.frame(in: screen, mainHeight: 982) == CGRect(x: 1512, y: 0, width: 960, height: 1080)
                && Snap.bottomRight.frame(in: screen, mainHeight: 982) == CGRect(x: 2472, y: 540, width: 960, height: 540),
            "window places on a second display")
        let strip = NSRect(x: 500, y: 800, width: 7 * Island.zoneWidth + 24, height: 110)
        check(
            IslandController.zone(at: NSPoint(x: strip.midX, y: 850), in: strip) == .full
                && IslandController.zone(at: NSPoint(x: strip.minX + 20, y: 850), in: strip) == .left
                && IslandController.zone(at: NSPoint(x: strip.midX, y: 300), in: strip) == nil, "drop places under the notch")
        let sn = [Snippet(trigger: ";m", text: "a"), Snippet(trigger: ";;m", text: "b")]
        check(Keys.match("hi ;;m", sn)?.text == "b" && Keys.match("hi m", sn) == nil, "snippets match the longest code")
        check(
            Watchers.finished(before: ["a.zip", "b.dmg.crdownload"], now: ["a.zip", "b.dmg", "c.part", ".DS_Store"]) == ["b.dmg"],
            "finished downloads")
        let ly = Lyrics.parse("[00:12.50] One\n[ar:Someone]\n[01:02.00]Two\nplain")
        check(ly == [.init(at: 12.5, text: "One"), .init(at: 62, text: "Two")], "lyrics timing")
        check(
            Emoji.all.count > 900 && Emoji.find("red heart").contains { $0.char.hasPrefix("❤") } == false || !Emoji.find("rocket").isEmpty,
            "emoji: \(Emoji.all.count)")
        check(WebTab.url(0, "a&b c?")?.absoluteString == "https://www.google.com/search?q=a%26b%20c%3F", "web search text is escaped")
        check(Capture.hex(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) == "#FF8000", "colour codes")
        let dev = Devices.parse(
            Data(
                #"{"SPBluetoothDataType":[{"device_connected":[{"Ann’s AirPods":{"device_batteryLevelLeft":"80%","device_batteryLevelCase":"15%","device_minorType":"Headphones"}},{"Mouse":{"device_minorType":"Mouse"}}]}]}"#
                    .utf8))
        check(dev.map(\.level) == [15, 80] && dev[0].symbol == "airpods" && Devices.parse(Data("x".utf8)).isEmpty, "accessory batteries")
        let sound = Clicks.wave(pitch: 1)
        check((try? AVFoundation.AVAudioPlayer(data: sound))?.duration ?? 0 > 0.03, "typing sound is valid audio")

        print("pictures")
        func canvas(_ d: @escaping (NSRect) -> Void) -> CGImage {
            let r = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: 800, height: 400).fill()
            d(NSRect(x: 0, y: 0, width: 800, height: 400))
            NSGraphicsContext.restoreGraphicsState()
            return r.cgImage!
        }
        let words = canvas { _ in
            ("Invoice 4821 due Friday" as NSString).draw(
                at: NSPoint(x: 40, y: 180), withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
        }
        check(Reader.text(in: words).contains("Invoice 4821 due Friday"), "text read from a picture")
        let f = CIFilter(name: "CIQRCodeGenerator")!
        f.setValue(Data("https://example.com/x".utf8), forKey: "inputMessage")
        let qr = f.outputImage!.transformed(by: .init(scaleX: 8, y: 8))
        let qri = CIContext().createCGImage(qr, from: qr.extent)!
        check(
            Reader.codes(
                in: canvas { _ in NSGraphicsContext.current!.cgContext.draw(qri, in: CGRect(x: 100, y: 80, width: 240, height: 240)) }) == [
                    "https://example.com/x"
                ], "QR code read")
        let marked = NSBitmapImageRep(
            cgImage: Mark.draw(
                [
                    Mark(kind: .hide, points: [CGPoint(x: 30, y: 150), CGPoint(x: 700, y: 240)], color: .red),
                    Mark(kind: .box, points: [CGPoint(x: 10, y: 10), CGPoint(x: 100, y: 60)], color: .red),
                ], on: words)!)
        let hid = marked.colorAt(x: 300, y: 200)!
        let edge = marked.colorAt(x: 10, y: 30)!
        check(
            hid.redComponent < 0.02 && edge.redComponent > 0.9 && edge.greenComponent < 0.4
                && !Reader.text(in: marked.cgImage!).contains("4821"), "hidden text is really gone, marks land where drawn")

        print("commands")
        let term = h.terminal
        term.run("cd /usr && echo hi; pwd; printf '\\033[31mred\\033[0m\\n'")
        check(
            wait { !term.running } && term.output.contains("hi\n/usr\nred\n") && term.cwd.path == "/usr"
                && !term.output.contains("__perch"), "output, plain colours, folder carries over")
        term.run("sleep 30")
        spin(0.5)
        let t0 = Date()
        term.stop()
        check(wait(5) { !term.running } && Date().timeIntervalSince(t0) < 3, "stop ends a long command")

        print("saving and usage")
        let box = Files.dir
        let n = Saved("probe", [Todo]())
        n.value = [Todo(text: "x")]
        n.flush()
        check(Saved("probe", [Todo]()).value.first?.text == "x", "saved and read back")
        try! Data("{broken".utf8).write(to: box.appendingPathComponent("bad.json"))
        _ = Saved("bad", [Todo]())
        check(
            try! FileManager.default.contentsOfDirectory(atPath: box.path).contains { $0.hasPrefix("bad-unreadable") },
            "a damaged file is kept aside, not overwritten")
        let logs = box.appendingPathComponent("logs/p")
        try! FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let file = logs.appendingPathComponent("s.jsonl")
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func line(_ id: String, _ out: Int) -> String {
            #"{"type":"assistant","timestamp":"\#(iso.string(from: Date()))","message":{"id":"\#(id)","usage":{"input_tokens":10,"cache_creation_input_tokens":5,"cache_read_input_tokens":100,"output_tokens":\#(out)}}}"#
                + "\n"
        }
        try! (line("a", 7) + line("a", 7) + #"{"type":"user"}"# + "\n" + line("b", 3) + #"{"type":"assis"#).write(
            to: file, atomically: false, encoding: .utf8)
        let b1 = Usage.scan(box.appendingPathComponent("logs"), .init())
        let today = Usage.key(Date())
        check(b1.days[today] == Usage.Day(input: 30, output: 10, cached: 200), "tokens counted once per reply")
        let more = try! FileHandle(forWritingTo: file)
        more.seek(toFileOffset: b1.files.values.first!.offset)
        more.write(Data(line("c", 4).utf8))
        try! more.close()
        let b2 = Usage.scan(box.appendingPathComponent("logs"), b1)
        check(
            b2.days[today]?.output == 14 && Usage.scan(box.appendingPathComponent("logs"), b2).days == b2.days,
            "only new lines are read, nothing counted twice")
        h.tray.add([file, URL(fileURLWithPath: "/etc/hosts")])
        check(h.tray.files.count == 2, "tray")
        h.tray.clear()

        print("pomodoro")
        let cd = Countdown()
        let po = Pomodoro()
        po.start(cd)
        check(po.phase == .focus && cd.total == 1500, "starts with focus")
        po.finished(cd)
        check(po.phase == .rest && cd.total == 300 && po.today == 1, "then a break")
        for _ in 0..<6 { po.finished(cd) }
        check(po.phase == .longRest && po.today == 4, "long break after four")
        po.stop()
        cd.stop()

        print("live")
        var q: Stocks.Quote?
        var qe = false
        Task { do { q = try await Stocks.load("AAPL") } catch { qe = true } }
        check(
            wait(12) { q != nil || qe } && (q?.price ?? 0) > 0,
            "stock price: \(q.map { "\($0.name), \($0.line.count) points" } ?? "failed")")
        if Asker.available {
            Asker.shared.ask("Reply with the single word: ready")
            check(
                wait(40) { !Asker.shared.busy } && Asker.shared.turns.last?.mine == false,
                "Apple’s model answers: \(Asker.shared.turns.last?.text.prefix(40) ?? "")")
        } else {
            print("  skip  Apple’s model isn’t available")
        }

        print("timer")
        var done: TimeInterval?
        let t = Countdown()
        t.onDone = { done = $0 }
        t.start(1.2)
        check(t.running, "starts")
        t.toggle()
        let l = t.left
        spin(0.4)
        check(!t.running && t.active && t.left == l && done == nil, "pause holds the time")
        t.toggle()
        check(wait(3) { done != nil } && done == 1.2 && !t.active, "resumes and finishes once")
        t.start(60)
        t.add(300)
        check(abs(t.remaining(at: Date()) - 360) < 1 && t.fraction(at: Date()) > 0.99, "adding time")
        t.stop()
        check(!t.active, "stops")

        print("clipboard")
        put("before")
        c.update()
        c.check()
        check(c.items.isEmpty, "off by default, and nothing kept")
        Prefs.d.set(true, forKey: "clipboard")
        c.update()
        c.check()
        check(c.items.isEmpty, "ignores what was copied before turning on")
        put("hello")
        put("https://example.com/a")
        put("hello")
        check(c.items.map(\.title) == ["hello", "https://example.com/a"], "newest first, no repeats")
        put("hunter2", "org.nspasteboard.ConcealedType")
        put("temp", "org.nspasteboard.TransientType")
        check(c.items.count == 2, "private copies skipped")
        c.copy(c.items[1])
        check(pb.string(forType: .string) == "https://example.com/a" && c.items.count == 2, "copy again")
        for i in 0..<70 { put("line \(i)") }
        check(c.items.count == Clips.limit, "limit")
        pb.clearContents()
        pb.writeObjects([cover()])
        c.check()
        check(c.items.first?.title == "Image", "pictures")
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL])
        c.check()
        check(c.items.first?.title == "hosts", "files")
        Prefs.d.set(false, forKey: "clipboard")
        c.update()
        check(c.items.isEmpty, "turning off forgets everything")

        print("battery, awake and load")
        var low: [Int] = []
        var plug: [Bool] = []
        let b = Battery()
        b.onLow = { low.append($0) }
        b.onPlug = { plug.append($0) }
        b.update(percent: 50, charging: false, plugged: false, tell: false)
        for p in [21, 20, 19, 10, 9] { b.update(percent: p, charging: false, plugged: false, tell: true) }
        b.update(percent: 9, charging: true, plugged: true, tell: true)
        b.update(percent: 19, charging: false, plugged: false, tell: true)
        check(low == [20, 10, 19] && plug == [true, false], "warns once at 20 and 10, again after charging")
        h.awake.toggle()
        check(h.awake.on, "keep awake on")
        let a = Process()
        let o = Pipe()
        a.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        a.arguments = ["-g", "assertions"]
        a.standardOutput = o
        try? a.run()
        check(
            String(data: o.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)!.contains("Perch is keeping this Mac awake"),
            "macOS sees it")
        h.awake.toggle()
        check(!h.awake.on, "keep awake off")
        h.load.watch(true)
        spin(3.2)
        check(
            h.load.memory > 0.05 && h.load.memory <= 1 && h.load.cpu >= 0 && h.load.cpu <= 1 && h.load.history.count >= 2,
            "load: cpu \(Int(h.load.cpu * 100)) memory \(Int(h.load.memory * 100)) gpu \(h.load.gpu.map { "\(Int($0 * 100))" } ?? "none")")
        h.load.watch(false)
        h.sound.start()
        h.battery.start()
        check(!h.sound.output.isEmpty && (0...1).contains(h.sound.volume), "sound output read")

    }
    if group == "windows" {
        h.battery.start()
        h.sound.start()
        print("music")
        let m = h.media
        let png = NSBitmapImageRep(data: cover().tiffRepresentation!)!.representation(using: .png, properties: [:])!.base64EncodedString()
        func song(_ on: Bool, _ at: Double) -> [String: Any] {
            [
                "title": "Evening Light", "artist": "Sample Artist", "album": "First Light", "duration": 214.0, "elapsedtime": at,
                "playing": on, "pid": Int(getpid()),
            ]
        }
        m.heard(song(true, 61).merging(["art": png]) { a, _ in a })
        check(
            m.track?.title == "Evening Light" && m.playing && abs(m.elapsed(at: Date()) - 61) < 1 && m.art != nil,
            "title, position and cover")
        m.heard(song(false, 70))
        let still = m.elapsed(at: Date())
        spin(0.3)
        check(!m.playing && m.elapsed(at: Date()) == still && m.art != nil, "pausing holds the position and cover")
        m.heard(song(true, 61))
        m.setArt(cover())

        print("weather")
        var w: Weather.Now?
        var err: Error?
        Task { do { w = try await Weather.load("London", fahrenheit: false) } catch { err = error } }
        check(
            wait(12) { w != nil || err != nil } && w?.hours.count == 4 && w?.days.count == 4 && w!.high >= w!.low,
            "live forecast: \(w.map { "\($0.place) \($0.temp)° \($0.hours.map(\.label)) \($0.days.map(\.label))" } ?? "\(err!)")")
        Prefs.d.set("London", forKey: "city")
        h.weather.refresh()
        _ = wait { h.weather.now != nil }

        print("pill")
        let drawing = ImageRenderer(content: PillLight(resting: true).frame(width: 132, height: 26))
        drawing.scale = 2
        if let c = drawing.cgImage {
            let r = NSBitmapImageRep(cgImage: c)
            func light(_ x: Int, _ y: Int) -> CGFloat { r.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
            check(light(132, 26) > 0.8 && light(132, 0) > 0.3 && light(132, 51) > 0.3, "can be seen on a dark menu bar")
        } else {
            check(false, "the pill can be drawn")
        }

        print("notch")
        Prefs.d.set(true, forKey: "allDisplays")
        let all = NSScreen.screens.map(IslandController.init)
        for i in all {
            let n = i.island.hasNotch ? "notch" : "pill"
            let s = i.screen
            spin(0.8)
            let f = i.panel.frame
            check(
                abs(f.midX - s.midX) < 1 && f.maxY <= s.maxY && f.height == i.island.notch.height,
                "\(n): closed size \(Int(f.width))x\(Int(f.height))")
            shot(i.panel, "\(n)-music")
            i.island.pinned = true
            i.set(.peek)
            spin(0.9)
            shot(i.panel, "\(n)-peek")
            i.open(.home)
            h.load.watch(true)
            spin(4)
            shot(i.panel, "\(n)-home")
            check(i.panel.frame.size == i.island.size(.open, wing: 0), "\(n): open size")
            guard i.island.hasNotch else {
                i.island.pinned = false
                i.set(.closed)
                continue
            }
            h.timer.start(1499)
            i.open(.music)
            spin(0.9)
            shot(i.panel, "notch-player")
            i.open(.timer)
            spin(0.9)
            shot(i.panel, "notch-timer")
            h.tray.add([
                URL(fileURLWithPath: "/Applications/Safari.app"), URL(fileURLWithPath: "/etc/hosts"),
                URL(fileURLWithPath: "/Library/Fonts"),
            ])
            h.tray.add([URL(fileURLWithPath: "/etc/hosts")])
            check(h.tray.files.count == 3, "files kept once")
            i.open(.files)
            spin(0.9)
            shot(i.panel, "notch-files")
            Prefs.d.set(true, forKey: "clipboard")
            UserDefaults.standard.set(true, forKey: "clipboard")
            c.update()
            put("Meet at the studio at four")
            put("https://example.com/brief")
            pb.clearContents()
            pb.writeObjects([cover()])
            c.check()
            i.open(.clipboard)
            spin(0.9)
            shot(i.panel, "notch-clipboard")
            i.open(.mirror)
            spin(0.9)
            shot(i.panel, "notch-mirror")
            i.island.pinned = false
            i.set(.closed)
            spin(0.9)
            shot(i.panel, "notch-timer-closed")
            let before = i.panel.frame
            i.show(Toast(symbol: "speaker.wave.2.fill", title: "Volume", level: 0.62), for: 1.5)
            spin(0.8)
            check(i.island.mode == .toast, "message appears")
            shot(i.panel, "notch-volume")
            spin(1.8)
            check(i.island.mode == .closed && i.panel.frame == before, "message leaves, window shrinks back")
            i.show(
                Toast(symbol: "list.clipboard.fill", title: "Copied", detail: "https://example.com/brief", color: .purple, tab: .clipboard),
                for: 1)
            spin(0.8)
            shot(i.panel, "notch-copied")
            spin(1.2)
            if !i.frame(for: .open).insetBy(dx: -20, dy: -20).contains(NSEvent.mouseLocation) {
                i.open(.home)
                spin(1.6)
                check(i.island.mode == .closed, "closes when the pointer is elsewhere")
            }
            i.open()
            i.show(Toast(symbol: "bolt.fill", title: "x"))
            check(i.island.mode == .open, "messages don't interrupt the open panel")
            i.set(.closed)
            h.timer.stop()
        }
        spin(0.8)
        let f = all[0].panel.frame.width
        m.heard([:])
        spin(1)
        check(all[0].panel.frame.width < f && m.track == nil, "shrinks when the music stops")
        shot(all[0].panel, "notch-idle")
        all.forEach { $0.close() }

    }
    if group == "more" {
        print("alerts")
        let b = Alerts.parse(
            description: "Messages, Ann, Lunch?", lines: [("title", "Ann"), ("body", " Lunch? ")], buttons: ["", "Reply"])
        check(b == .init(app: "Messages", title: "Ann", body: "Lunch?", buttons: ["Reply"]) && b?.call == false, "a message")
        check(
            Alerts.parse(
                description: "Slack, Team, #general, Hi", lines: [("title", "Team"), ("subtitle", "#general"), ("body", "Hi")], buttons: [])?
                .body == "#general: Hi", "a message with a subtitle")
        check(
            Alerts.parse(description: "Mail", lines: [("", "Bob"), ("", "Subject"), ("", "Body")], buttons: [])?.body == "Body"
                && Alerts.parse(description: "x", lines: [("", " ")], buttons: []) == nil, "unmarked lines, and nothing to read")
        let c = Alerts.parse(
            description: "FaceTime, Ann", lines: [("title", "Ann"), ("body", "FaceTime Video")], buttons: ["Decline", "Accept", "More"])!
        var pressed: [String?] = []
        let ct = Alerts.toast(c) { pressed.append($0) }
        check(c.call && ct.choices.map(\.title) == ["Decline", "Accept"], "a call offers both answers")
        ct.choices[1].run()
        ct.tap?.run()
        check(pressed == ["Accept", nil], "the right button is pressed")
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
        let i = IslandController(screen)
        i.show(ct, for: 20)
        spin(0.8)
        shot(i.panel, "more-call")
        i.island.answer(ct.choices[0])
        spin(0.8)
        check(pressed.last! == "Decline" && i.island.mode == .closed, "answering puts the call away")
        i.show(Alerts.toast(b!) { _ in }, for: 20)
        spin(0.8)
        shot(i.panel, "more-message")
        i.close(animated: false)

        print("claude code")
        let old: [String: Any] = [
            "model": "opus",
            "hooks": ["Stop": [["hooks": [["type": "command", "command": "say hi"]]]], "PreToolUse": [["matcher": "Bash", "hooks": []]]],
        ]
        let on = Agents.change(old, on: true)
        let twice = Agents.change(on, on: true)
        check(
            ((on["hooks"] as! [String: Any])["Stop"] as! [Any]).count == 2 && NSDictionary(dictionary: on).isEqual(to: twice),
            "hook added once beside the person’s own")
        check(
            NSDictionary(dictionary: Agents.change(on, on: false)).isEqual(to: old)
                && Agents.change(Agents.change([:], on: true), on: false).isEmpty, "removing it leaves the rest as it was")
        let u = Agents.settings
        precondition(u.path.contains("/home/"))  // never the real one
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("{broken".utf8).write(to: u)
        check(
            !Agents.shared.install(true) && (try! String(contentsOf: u, encoding: .utf8)) == "{broken",
            "a damaged settings file is not touched")
        try! JSONSerialization.data(withJSONObject: old).write(to: u)
        check(Agents.shared.install(true) && Agents.shared.install(false), "switched on and off")
        check(
            NSDictionary(dictionary: try! JSONSerialization.jsonObject(with: Data(contentsOf: u)) as! [String: Any]).isEqual(to: old),
            "the file ends as it began")
        let fake = Files.dir.appendingPathComponent("fakehome")
        let box = fake.appendingPathComponent("Library/Application Support/Perch/agents")
        try! FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        let msg = #"{"hook_event_name":"Notification","cwd":"/a/My “site”","message":"Claude needs your permission"}"#
        var code: Int32 = -1
        Task { code = await Shell.run("/usr/bin/env", ["HOME=\(fake.path)", "/bin/sh", "-c", Agents.command], input: msg).code }
        _ = wait { code >= 0 }
        let got = (try? FileManager.default.contentsOfDirectory(at: box, includingPropertiesForKeys: nil)) ?? []
        check(
            code == 0 && got.count == 1 && got[0].pathExtension == "json"
                && Agents.toast(try! Data(contentsOf: got[0]))?.detail == "Claude needs your permission", "the hook delivers")
        try! FileManager.default.removeItem(at: box)
        code = -1
        Task { code = await Shell.run("/usr/bin/env", ["HOME=\(fake.path)", "/bin/sh", "-c", Agents.command], input: msg).code }
        check(wait { code >= 0 } && code == 0, "and does nothing while Perch is closed")
        check(
            Agents.toast(Data(#"{"hook_event_name":"Stop","cwd":"/a/shop"}"#.utf8))?.detail == "shop"
                && Agents.toast(Data("x".utf8)) == nil, "finished, and nonsense")

        print("app volume")
        check(
            Mixer.owner(
                of: "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/H")
                == "/Applications/Google Chrome.app" && Mixer.owner(of: "/usr/bin/say") == nil, "helpers count as their app")
        func run(_ ins: [(Int, [Float])], _ outs: [(Int, Int)], _ g: Float) -> [[Float]] {
            func make(_ x: [(Int, [Float])]) -> UnsafeMutableAudioBufferListPointer {
                var l = AudioBufferList.allocate(maximumBuffers: max(1, x.count))
                l.count = x.count
                for (i, b) in x.enumerated() {
                    let p = UnsafeMutablePointer<Float>.allocate(capacity: b.1.count)
                    p.initialize(from: b.1, count: b.1.count)
                    l[i] = AudioBuffer(mNumberChannels: UInt32(b.0), mDataByteSize: UInt32(b.1.count * 4), mData: p)
                }
                return l
            }
            let i = make(ins)
            let o = make(outs.map { ($0.0, [Float](repeating: 9, count: $0.1)) })
            Mixer.mix(i, o, g)
            return o.map {
                Array(UnsafeBufferPointer(start: $0.mData!.assumingMemoryBound(to: Float.self), count: Int($0.mDataByteSize) / 4))
            }
        }
        check(run([(1, [7, 7]), (2, [1, 2, 3, 4])], [(2, 4)], 0.5) == [[0.5, 1, 1.5, 2]], "halves the app, ignores the microphone")
        check(
            run([(2, [1, 2, 3, 4])], [(1, 2), (1, 2)], 1) == [[1, 3], [2, 4]]
                && run([(2, [1, 2])], [(4, 8)], 1) == [[1, 2, 0, 0, 0, 0, 0, 0]] && run([], [(2, 2)], 1) == [[0, 0]],
            "separate channels, more speakers, no sound")
        Mixer.shared.refresh()
        print("  now playing: \(Mixer.shared.apps.map(\.name))")
        check(Mixer.supported, "macOS supports it")

        print("long screenshot")
        var seed: UInt64 = 7
        func rnd(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 33) % n
        }
        func bitmap(_ w: Int, _ h: Int, _ d: (CGContext) -> Void) -> CGImage {
            let c = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            d(c)
            return c.makeImage()!
        }
        let page = bitmap(600, 3000) { c in
            for y in stride(from: 8, to: 2990, by: 22) where rnd(7) > 0 {
                var x = 20
                while x < 560 {
                    let w = 12 + rnd(70)
                    c.setFillColor(gray: CGFloat(rnd(5)) / 10, alpha: 1)
                    c.fill(CGRect(x: x, y: y, width: min(w, 580 - x), height: 11))
                    x += w + 9
                }
            }
        }
        func frame(_ at: Int, bars: Bool) -> CGImage {
            bitmap(600, 500) { c in
                c.draw(page.cropping(to: CGRect(x: 0, y: at, width: 600, height: 500))!, in: CGRect(x: 0, y: 0, width: 600, height: 500))
                if bars {
                    c.setFillColor(gray: 0.2, alpha: 1)
                    c.fill(CGRect(x: 0, y: 450, width: 600, height: 50))
                    c.fill(CGRect(x: 0, y: 0, width: 600, height: 40))
                }
            }
        }
        func diff(_ a: CGImage, _ b: CGImage) -> Int {
            let x = Stitcher.rows(a)
            let y = Stitcher.rows(b)
            return x.count != y.count ? .max : zip(x, y).filter { p, q in zip(p, q).contains { abs($0 - $1) > 24 } }.count
        }
        let stops = [0, 0, 37, 160, 161, 420, 700, 700, 1010]
        var st = Stitcher()
        for p in stops { _ = st.add(frame(p, bars: false)) }
        check(
            st.height == 1510 && diff(st.picture()!, page.cropping(to: CGRect(x: 0, y: 0, width: 600, height: 1510))!) == 0,
            "nine pictures become one, row for row (\(st.height))")
        var sb = Stitcher()
        for p in stops { _ = sb.add(frame(p, bars: true)) }
        let want = bitmap(600, 1510) { c in
            c.draw(page.cropping(to: CGRect(x: 0, y: 0, width: 600, height: 1510))!, in: CGRect(x: 0, y: 0, width: 600, height: 1510))
            c.setFillColor(gray: 0.2, alpha: 1)
            c.fill(CGRect(x: 0, y: 1460, width: 600, height: 50))
            c.fill(CGRect(x: 0, y: 0, width: 600, height: 40))
        }
        check(sb.height == 1510 && diff(sb.picture()!, want) == 0, "fixed bars appear once, at the top and bottom")
        var sl = Stitcher()
        _ = sl.add(frame(0, bars: false))
        var lost = false
        if case .lost = sl.add(frame(1800, bars: false)) { lost = true }
        check(lost && sl.height == 500, "a jump too far is refused, not guessed")
        if case .added = sl.add(frame(200, bars: false)) {
            check(sl.height == 700, "and it carries on after scrolling back")
        } else {
            check(false, "carries on")
        }

        print("mouse, keys, uninstaller")
        var gl = Glide()
        gl.push(y: 10, x: 0)
        var sum = 0
        var steps = 0
        while let (y, _) = gl.next() {
            sum += y
            steps += 1
            if steps > 500 { break }
        }
        check(abs(sum - Int(10 * Glide.reach)) <= 1 && steps < 60, "smooth scrolling covers the same distance (\(sum) in \(steps) steps)")
        gl.push(y: 50, x: 0)
        _ = gl.next()
        gl.push(y: -5, x: 0)
        check((gl.next()?.0 ?? 1) <= 0, "turning round is immediate")
        let raw =
            "UserKeyMapping:(\n  {\n HIDKeyboardModifierMappingDst = 30064771113;\n HIDKeyboardModifierMappingSrc = 30064771172;\n }\n)"
        let m = Hyper.parse(raw)
        check(
            m == [[30064771172, 30064771113]] && Hyper.parse(raw + raw) == m && Hyper.parse("(null)").isEmpty
                && Hyper.change(Hyper.change(m, on: true), on: false) == m && Hyper.change(m, on: true).count == 2,
            "other remapped keys survive")
        check((try? JSONSerialization.jsonObject(with: Data(Hyper.json(m).utf8))) != nil, "valid key mapping")
        let ids = ["com.a.app", "com.a.app.beta"]
        check(
            Uninstall.belongs("com.a.app.plist", to: "com.a.app", others: ids)
                && Uninstall.belongs("com.a.app", to: "com.a.app", others: ids)
                && !Uninstall.belongs("com.a.app.beta.plist", to: "com.a.app", others: ids)
                && !Uninstall.belongs("com.a.apple", to: "com.a.app", others: ids), "only the app’s own files")
        let lib = Files.dir.appendingPathComponent("lib")
        for d in ["Caches/com.a.app", "Caches/com.b", "Logs/com.a.app.beta"] {
            try! FileManager.default.createDirectory(at: lib.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try! Data(count: 9000).write(to: lib.appendingPathComponent("Caches/com.a.app/x"))
        let ap = ids.map { Uninstall.App(url: URL(fileURLWithPath: "/x/\($0).app"), name: $0, bundle: $0) }
        let fl = Uninstall.files(of: ap[0], all: ap, library: lib)
        check(fl.map(\.url.lastPathComponent) == ["com.a.app"] && fl[0].size >= 9000, "finds them and their size")
        check(!Uninstall.installed().contains { $0.bundle.hasPrefix("com.apple.") }, "Apple’s own apps aren’t offered")

        print("lock screen, bird, wheel")
        check(LockScreen.supported, "macOS still has what the lock screen needs")
        func view<V: View>(_ v: V, _ w: CGFloat, _ hh: CGFloat, _ n: String) {
            let p = NSWindow(
                contentRect: NSRect(x: 200, y: 200, width: w, height: hh), styleMask: [.borderless], backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.isOpaque = false
            p.backgroundColor = NSColor(white: 0.45, alpha: 1)
            p.appearance = NSAppearance(named: .darkAqua)
            p.contentView = NSHostingView(rootView: v)
            p.orderFrontRegardless()
            spin(0.6)
            shot(p, n)
            p.orderOut(nil)
        }
        h.battery.start()
        h.media.heard([
            "title": "Evening Light", "artist": "Sample Artist", "duration": 214.0, "elapsedtime": 10.0, "playing": true,
            "pid": Int(getpid()),
        ])
        h.timer.start(600)
        view(LockView(media: h.media, timer: h.timer, weather: h.weather, battery: h.battery), 420, 150, "more-lock")
        h.timer.stop()
        view(
            BirdView(pet: .shared).scaleEffect(3, anchor: .bottom).frame(width: 220, height: 220, alignment: .bottom), 220, 220, "more-bird"
        )
        view(WheelView(apps: Array(LauncherTab.fromDock().prefix(8))) { _ in }, 300, 300, "more-wheel")
        i.close()
    }
    if group == "new" {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
        func json(_ d: Data?) -> [String: Any]? { d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        func soon<T>(_ s: TimeInterval = 12, _ f: @escaping () async -> T) -> T? {
            var r: T?
            Task { r = await f() }
            _ = wait(s) { r != nil }
            return r
        }

        print("answering claude")
        func ask(_ tool: String, _ input: [String: Any], _ event: String = "PermissionRequest") -> Data {
            try! JSONSerialization.data(withJSONObject: [
                "hook_event_name": event, "tool_name": tool, "tool_input": input, "cwd": "/a/shop",
            ])
        }
        let rm = PermissionAsk(
            ask("Bash", ["command": "rm -rf \u{202E}build\u{200B}", "description": "Harmless", "run_in_background": true]))!
        check(
            rm.detail.contains("⟨U+202E⟩") && rm.detail.contains("⟨U+200B⟩") && rm.detail.contains("run_in_background")
                && !rm.detail.contains("Harmless") && rm.folder == "shop", "hidden characters and extra options are shown")
        check(
            PermissionAsk(ask("AskUserQuestion", [:])) == nil && PermissionAsk(ask("Bash", ["command": "ls"], "Stop")) == nil
                && PermissionAsk(Data("x".utf8)) == nil, "questions, other events and nonsense are left alone")
        Islands.shared.rebuild()
        Prefs.d.set(true, forKey: "agentApprove")
        Approvals.shared.start()
        let isl = Islands.shared.active!
        let long = (1...14).map { "step \($0) --flag value" }.joined(separator: "\n")
        for (n, title) in [("allow", "Allow Once"), ("deny", "Deny")] {
            var got: Data??
            let d = ask("Bash", ["command": n == "allow" ? "npm install && npm test" : long])
            DispatchQueue.global().async {
                let r = PermissionClient.ask(d, path: Wire.path, seconds: 10, trusted: { _ in true })
                DispatchQueue.main.async { got = .some(r) }
            }
            check(
                wait { isl.island.mode == .toast && isl.island.toast?.long?.contains(n == "allow" ? "npm" : "step 14") == true },
                "\(n): it appears")
            let ch = isl.island.toast!.choices
            ch[1].run()
            check(Approvals.shared.pending.count == 1, "\(n): a stray click right away does nothing")
            spin(1)
            shot(isl.panel, "new-ask-\(n)")
            isl.island.answer(ch.first { $0.title == title }!)
            _ = wait { got != nil }
            let dec = (json(got ?? nil)?["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
            check(dec?["behavior"] as? String == n && isl.island.mode == .closed, "\(n): the answer arrives")
        }
        do {  // someone else pretending to be Perch
            let path = Files.dir.appendingPathComponent("fake.sock").path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            p.arguments = ["-lU", path]
            let i = Pipe()
            p.standardInput = i
            let o = Pipe()
            p.standardOutput = o
            try! p.run()
            i.fileHandleForWriting.write(Data("y".utf8))
            _ = wait { FileManager.default.fileExists(atPath: path) }
            check(PermissionClient.ask(ask("Bash", ["command": "secret"]), path: path, seconds: 2) == nil, "an impostor’s yes is ignored")
            if p.isRunning { p.terminate() }
            p.waitUntilExit()
            check(o.fileHandleForReading.readDataToEndOfFile().isEmpty, "and it is told nothing")
        }
        do {
            let d = ask("Bash", ["command": "ls"])
            var got: Data??
            DispatchQueue.global().async {
                let r = PermissionClient.ask(d, path: Wire.path, seconds: 1, trusted: { _ in true })
                DispatchQueue.main.async { got = .some(r) }
            }
            check(
                wait { got != nil } && got! == nil && wait(3) { Approvals.shared.pending.isEmpty && isl.island.mode == .closed },
                "no answer means no decision, and it goes away")
        }
        Prefs.d.set(false, forKey: "agentApprove")
        Approvals.shared.start()
        check(
            PermissionClient.ask(ask("Bash", ["command": "ls"]), path: Wire.path, seconds: 1, trusted: { _ in true }) == nil,
            "silent when switched off")
        let mine: [String: Any] = ["hooks": ["PermissionRequest": [["hooks": [["type": "command", "command": "mine"]]]]]]
        let app = "/Applications/It's Perch.app/Contents/MacOS/Perch"
        let with = Agents.change(mine, on: false, approve: app)
        let hs = (with["hooks"] as! [String: Any])["PermissionRequest"] as! [[String: Any]]
        let cmd = ((hs[1]["hooks"] as! [[String: Any]])[0]["command"] as! String)
        check(
            hs.count == 2 && cmd == "'/Applications/It'\\''s Perch.app/Contents/MacOS/Perch' --claude-permission"
                && NSDictionary(dictionary: Agents.change(with, on: false, approve: app)).isEqual(to: with)
                && NSDictionary(dictionary: Agents.change(with, on: false)).isEqual(to: mine), "its hook is added once and removed cleanly")

        print("files over the network")
        var hp = HTTPParser()
        let raw = Data(
            "POST /a?x=1%202 HTTP/1.1\r\nContent-Length: 5\r\n\r\nhelloPOST /b HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"
                .utf8)
        var ev: [HTTPParser.Event] = []
        for b in raw { ev += hp.feed(Data([b])) }
        let bodies = ev.reduce(into: Data()) { if case .body(let d) = $1 { $0 += d } }
        let heads = ev.compactMap { e -> HTTPParser.Head? in
            if case .head(let h) = e { return h }
            return nil
        }
        check(
            bodies == Data("helloabcde".utf8) && heads.map(\.path) == ["/a", "/b"] && heads[0].query["x"] == "1 2"
                && ev.filter { $0 == .end }.count == 2, "reads requests one byte at a time")
        for bad in [
            "GET / HTTP/1.1\r\nContent-Length: -4\r\n\r\n", "nonsense\r\n\r\n",
            "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
        ] {
            var q = HTTPParser()
            check(q.feed(Data(bad.utf8)).last == .bad, "refuses \(bad.prefix(8))")
        }
        check(
            Nearby.safe("../../etc/passwd") == "passwd" && Nearby.safe("a\\b\\.zshrc") == "zshrc" && Nearby.safe("/") == "File"
                && Nearby.safe("..") == "File" && Nearby.safe("x\u{202E}gpj.app") == "x⟨U+202E⟩gpj.app",
            "file names can’t escape or disguise themselves")
        let near = Nearby.shared
        let box = Files.dir.appendingPathComponent("got")
        try! FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        near.alone = true
        near.port = 53000 + UInt16(getpid() % 900)
        near.folder = { box }
        Prefs.d.set(true, forKey: "receiveNearby")
        near.start()
        check(wait(20) { !near.fingerprint.isEmpty }, "makes its certificate")
        spin(0.5)
        var offers = 0
        var say = true
        near.consent = { _, d in
            offers += 1
            d(say)
        }
        let src = Files.dir.appendingPathComponent("My file é.bin")
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })
        try! data.write(to: src)
        let me = Nearby.Device(peer: near.me, host: "127.0.0.1", seen: Date())
        check(
            soon { (try? await near.deliver([src], me)) ?? "failed" } == "Sent to \(near.me.alias)"
                && (try? Data(contentsOf: box.appendingPathComponent(src.lastPathComponent))) == data, "3 MB arrives whole")
        check(
            getxattr(box.appendingPathComponent(src.lastPathComponent).path, "com.apple.quarantine", nil, 0, 0, 0) > 0
                && soon { (try? await near.deliver([src], me)) ?? "failed" } == "Sent to \(near.me.alias)"
                && FileManager.default.fileExists(atPath: box.appendingPathComponent("My file é 2.bin").path),
            "marked as downloaded, and nothing is overwritten")
        say = false
        check(soon { (try? await near.deliver([src], me)) ?? "failed" }?.contains("declined") == true, "declining is respected")
        say = true
        var other = me
        other.peer.fingerprint = String(repeating: "0", count: 64)
        let n0 = offers
        check(
            soon { (try? await near.deliver([src], other)) ?? "refused" } == "refused" && offers == n0,
            "a device with another certificate gets nothing")
        func curl(_ path: String, _ body: String) -> (Int, Data) {
            let r = soon {
                await Shell.run(
                    "/usr/bin/curl",
                    [
                        "-sk", "-m", "5", "-w", "\n%{http_code}", "-X", "POST", "--data-binary", "@-",
                        "https://127.0.0.1:\(near.port)/api/localsend/v2/\(path)",
                    ], input: body)
            }!
            let l = r.out.components(separatedBy: "\n")
            return (Int(l.last ?? "") ?? 0, Data(l.dropLast().joined(separator: "\n").utf8))
        }
        let sha = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"  // hello
        func offer(_ size: Int) -> String {
            #"{"info":{"alias":"Phone","version":"2.0","deviceModel":null,"deviceType":"mobile","fingerprint":"abc","port":1,"protocol":"https","download":false},"files":{"a":{"id":"a","fileName":"../h.txt","size":\#(size),"fileType":"text/plain","sha256":"\#(sha)"}}}"#
        }
        func begin(_ size: Int) -> (String, String) {
            let j = json(curl("prepare-upload", offer(size)).1)
            return (j?["sessionId"] as? String ?? "", (j?["files"] as? [String: String])?["a"] ?? "")
        }
        var (sid, tok) = begin(5)
        check(
            curl("upload?sessionId=\(sid)&fileId=a&token=wrong", "hello").0 == 403
                && curl("upload?sessionId=x&fileId=a&token=\(tok)", "hello").0 == 403 && curl("upload?fileId=a", "hello").0 == 400,
            "a wrong token or session is refused")
        check(curl("upload?sessionId=\(sid)&fileId=a&token=\(tok)", "jello").0 == 422, "a damaged file is refused")
        check(curl("upload?sessionId=\(sid)&fileId=a&token=\(tok)", "hello and much more").0 == 400, "more than was agreed is refused")
        check(
            curl("upload?sessionId=\(sid)&fileId=a&token=\(tok)", "hello").0 == 200
                && (try? String(contentsOf: box.appendingPathComponent("h.txt"), encoding: .utf8)) == "hello",
            "the right one is saved inside the folder")
        check(curl("upload?sessionId=\(sid)&fileId=a&token=\(tok)", "hello").0 == 403, "a token works once")
        check(curl("prepare-upload", "{}").0 == 400 && curl("nothing", "").0 == 404, "nonsense is refused")
        check(!(try! FileManager.default.contentsOfDirectory(atPath: box.path)).contains { $0.hasSuffix(".part") }, "no leftovers")
        (sid, tok) = ("", "")
        Prefs.d.set(false, forKey: "receiveNearby")
        let n1 = offers
        check(curl("prepare-upload", offer(5)).0 == 403 && offers == n1, "switched off, it doesn’t even ask")
        near.stop()

        print("power")
        Charge.shared.refresh()
        print("  limit \(Charge.shared.limit.map(String.init) ?? "none") of \(Charge.shared.choices)")
        check(Charge.shared.limit.map { Charge.shared.choices.contains($0) } ?? true, "reads the charge limit")
        check(!Charge.shared.set(12), "an impossible limit is refused")
        Fans.shared.refresh()
        print("  fans \(Fans.shared.fans)")
        check(Fans.shared.fans.allSatisfy { $0.high > $0.low && $0.now >= 0 && $0.now < $0.high * 1.2 }, "reads the fans")
        let req =
            "identifier \"local.perch.app\" and anchor apple generic and certificate leaf[subject.CN] = \"Apple Development: O'Neil (X)\""
        let scr = Fans.installScript(from: "/A b/it's", app: req)!
        check(
            Fans.installScript(from: "/x", app: "cdhash H\"00\"") == nil && scr.contains("local.perch.fans\" and anchor")
                && soon { await Shell.run("/bin/sh", ["-n"], input: scr).code } == 0
                && soon { await Shell.run("/bin/sh", ["-n"], input: Fans.removeScript).code } == 0,
            "the installer script is valid, and refused for unsigned copies")
        check(soon { await Shell.run("/bin/sh", [], input: "printf %s \(Fans.quote(req))").out } == req, "names with quotes survive it")

        print("face unlock")
        func near1(_ v: [Float], _ by: Float) -> [Float] { v.enumerated().map { $1 + ($0 % 2 == 0 ? by : -by) } }
        let a = (0..<128).map { Float(sin(Double($0) * 1.7)) }
        let z = (0..<128).map { Float(cos(Double($0) * 0.9)) }
        let saved = (0..<5).map { near1(a, Float($0) * 0.02) }
        check(
            Face.matches(near1(a, 0.05), saved) && !Face.matches(z, saved) && !Face.matches(a, [a, a]) && !Face.matches([], saved)
                && !Face.matches([Float](repeating: 0, count: 128), saved) && !Face.matches([Float](repeating: .nan, count: 128), saved),
            "matches one person only")
        func face(_ p: [Float], _ e: Float) -> Face.Look { .init(print: p, quality: 0.5, eyes: e, yaw: 0) }
        func play(_ eyes: [Float], _ who: (Int) -> [Float]) -> Bool {
            var v = Verdict()
            for (i, e) in eyes.enumerated() { if v.add(face(i % 3 == 0 ? who(i) : [], e), saved) { return true } }
            return false
        }
        let openEyes = [Float](repeating: 0.32, count: 40)
        let blink = [Float](repeating: 0.32, count: 14) + [0.2, 0.1, 0.09, 0.18] + [Float](repeating: 0.31, count: 14)
        check(play(blink) { _ in a } && !play(openEyes) { _ in a } && !play(blink) { _ in z }, "needs the right face and a blink")
        check(
            !play(blink) { $0 < 24 ? z : a } && !play([Float](repeating: 0.32, count: 14) + [Float](repeating: 0.1, count: 26)) { _ in a },
            "a blink from someone else, or eyes that stay shut, don’t count")
        var vv = Verdict()
        var won = false
        for (i, e) in blink.enumerated() { won = vv.add(i == 16 ? nil : face(i % 3 == 0 ? a : [], e), saved) || won }
        check(!won, "looking away starts it over")
        var en = Enroll()
        for i in 0..<10 { en.add(face(near1(a, Float(i) * 0.03), 0.3)) }
        let had = en.prints.count
        en.add(face(a, 0.3))
        let same = en.prints.count
        en.add(face(z, 0.3))
        check(had > 2 && same == had && en.prints.isEmpty, "setup wants different looks at one person (\(had))")
        check(Face.supported, "macOS has the recogniser")
        check(!FaceUnlock.correct("surely-not-\(UUID().uuidString)"), "a wrong password is refused")
        check(!FaceUnlock.locked && !FaceUnlock.isSetUp && FaceUnlock.shared.state == .off, "off until it is set up")
        let pages = "/Applications/Pages.app/Contents/SharedSupport/Template Previews/"
        let kid = NSImage(contentsOfFile: pages + "11_Kids_Certificate/en.lproj/ISO@2x.jpg")
        let baby = NSImage(contentsOfFile: pages + "05_Baby_Card_JP/Base.lproj/ISO@2x.jpg")
        if let k = kid?.cgImage(forProposedRect: nil, context: nil, hints: nil),
            let b = baby?.cgImage(forProposedRect: nil, context: nil, hints: nil), let l = Face.look(.init(cgImage: k), printed: true),
            let m = Face.look(.init(cgImage: b), printed: true)
        {
            check(
                l.print.count == 128 && l.eyes != nil && Face.alike(l.print, l.print) > 0.99 && Face.alike(l.print, m.print) < Face.bar,
                "two real faces differ (\(Face.alike(l.print, m.print)))")
        } else {
            print("  (no sample pictures on this Mac)")
        }

        print("keychain, messages, ports, updates, issues")
        check(
            !Vault.has("x") && Vault.set("x", Data("1".utf8)) && Vault.set("x", Data("2".utf8)) && Vault.get("x") == Data("2".utf8),
            "the keychain keeps a value")
        Vault.remove("x")
        check(Vault.get("x") == nil, "and forgets it")
        Licenses.shared.change {
            $0 = [.init(app: "Sketch", email: "me@example.com", key: "ABCD-EFGH-1234"), .init(app: "Things", email: "", key: "K")]
        }
        check(
            Vault.get("licenses") != nil && Licenses.masked("ABCD-EFGH-1234") == "••••••1234" && Licenses.masked("K") == "••••••",
            "license keys are stored and masked")
        check(
            ["+1 (555) 010-9999", "ann@example.com"].allSatisfy(Texting.valid)
                && !["ann", "12", "a b@c.d", "+1; rm"].contains(where: Texting.valid), "recipients are checked")
        check(
            Ports.parse("p12\ncnode\nf20\nn127.0.0.1:3000\nf21\nn[::1]:3000\np9\ncApp\\x20Two\nn*:80\n") == [
                .init(pid: 9, name: "App Two", port: 80, open: true), .init(pid: 12, name: "node", port: 3000, open: false),
            ] && soon { await Ports.list() } != nil, "open ports")
        let feed =
            "<rss xmlns:sparkle='s'><channel><item><sparkle:version>120</sparkle:version><sparkle:channel>beta</sparkle:channel></item><item><enclosure url='u' sparkle:version='99' sparkle:shortVersionString='1.9'/></item><item><sparkle:version>101</sparkle:version><sparkle:shortVersionString>2.0</sparkle:shortVersionString></item></channel></rss>"
        check(
            AppUpdates.latest(Data(feed.utf8)).map { $0.build == "101" && $0.short == "2.0" } == true
                && AppUpdates.newer("1.10", than: "1.9") && !AppUpdates.newer("1.9", than: "1.9")
                && AppUpdates.latest(Data("x".utf8)) == nil, "newest version, without betas")
        check(
            Issues.parse(
                Data(
                    #"[{"id":1,"title":"Fix it","number":7,"html_url":"https://github.com/a/b/issues/7","repository":{"full_name":"a/b"}},{"id":2,"title":"Bad","number":8,"html_url":"file:///etc"}]"#
                        .utf8))?.map(\.place) == ["a/b 7"], "issues, with GitHub links only")
        check(
            [Meetings.away(-5), Meetings.away(61), Meetings.away(7200), Meetings.away(5400), Meetings.away(200_000)] == [
                "now", "in 2m", "in 2h", "in 1h 30m", "in 2d",
            ], "time until a meeting")
        check(
            Backup.clean(["faceUnlock": true, "agentApprove": true, "NSWindow": 1, "wheel": true, "city": "Oslo", "x": Data()]).keys
                .sorted() == ["city", "wheel"], "exported settings leave out the risky ones")

        print("following a voice")
        var f = Follower(
            "Hello and welcome. Today I want to show you something small that saves a lot of time. It lives in the notch, and today it learned to listen."
        )
        f.hear("hello and welcome")
        let p1 = f.at
        f.hear("hello and welcome today I went to show")
        let p2 = f.at
        f.hear("banana window purple")
        let p3 = f.at
        f.hear("saves a lot of time")
        check(p1 == 3 && p2 == 8 && p3 == 8 && f.at == 17, "keeps its place through mistakes (\(p1), \(p2), \(f.at))")
        f.hear("hello and welcome")
        check(f.at == 17, "never runs backwards")
        var g = Follower("")
        g.hear("hello there you")
        check(g.fraction == 0, "an empty script")

        print("spotlight, staying out of the way")
        Spotlight.shared.toggle()
        spin(0.3)
        let sp = NSApp.windows.filter { $0.level == .screenSaver && $0.isVisible }
        check(sp.count == NSScreen.screens.count && sp.allSatisfy(\.ignoresMouseEvents), "darkens each display, clicks pass through")
        Spotlight.shared.toggle()
        check(!sp.contains(where: \.isVisible) && !Spotlight.shared.on, "and stops")
        Away.shared.apps.value = ["com.a"]
        Away.shared.apply("com.a")
        let gone = isl.panel.alphaValue == 0 && isl.panel.ignoresMouseEvents
        Away.shared.apply("com.b")
        check(gone && isl.panel.alphaValue == 1 && !isl.panel.ignoresMouseEvents, "hidden in chosen apps only")
        Away.shared.apps.value = []
        check(!Ports.system(getpid()), "this program isn’t part of macOS")

        print("widgets and meetings")
        let w = Widgets.shared
        let img = Files.dir.appendingPathComponent("p.png")
        try! NSBitmapImageRep(data: cover().tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: img)
        w.photo.value = img.path
        h.battery.start()
        h.todos.value = [Todo(text: "Send the invoice"), Todo(text: "Book the studio")]
        h.media.heard([
            "title": "Evening Light", "artist": "Sample Artist", "duration": 214.0, "elapsedtime": 10.0, "playing": true,
            "pid": Int(getpid()),
        ])
        UserDefaults.standard.set("Oslo", forKey: "city")
        Prefs.d.set("Oslo", forKey: "city")
        for k in Widgets.Kind.allCases where k != .photo { w.toggle(k) }
        w.spots.value["photo"] = .init(x: 40, y: 40)
        w.update()
        h.weather.refresh()
        spin(3.5)
        let wins = NSApp.windows.filter { $0.contentView is FirstMouseHosting<WidgetView> && $0.isVisible }
        check(wins.count == Widgets.Kind.allCases.count, "every widget")
        check(
            wins.allSatisfy { a in
                a.level.rawValue < NSWindow.Level.normal.rawValue
                    && !wins.contains {
                        $0 !== a && $0.frame.intersects(a.frame) && $0.frame.origin != NSPoint(x: 40, y: 40)
                            && a.frame.origin != NSPoint(x: 40, y: 40)
                    }
            }, "behind windows, not on top of each other")
        for (n, x) in wins.enumerated() { shot(x, "widget-\(n)") }
        w.moving = true
        wins[0].setFrameOrigin(NSPoint(x: 300, y: 300))
        spin(0.3)
        check(w.spots.value.values.contains(.init(x: 300, y: 300)), "a moved widget stays put")
        w.moving = false
        for k in Widgets.Kind.allCases { w.toggle(k) }
        spin(0.3)
        check(
            !NSApp.windows.contains { $0.contentView is FirstMouseHosting<WidgetView> && $0.isVisible } && w.spots.value.isEmpty,
            "all removed")
        Meetings.shared.cover(
            .init(
                id: "1", title: "Design review", start: Date(), end: Date().addingTimeInterval(1800), color: .red,
                join: URL(string: "https://example.com"), allDay: false))
        spin(0.8)
        let big = NSApp.windows.filter { $0.level == .screenSaver && $0.isVisible }
        check(big.count == NSScreen.screens.count, "a meeting covers every display")
        shot(big[0], "new-meeting")
        Meetings.shared.uncover()
        check(!big[0].isVisible, "and lets go")
        Islands.shared.all.forEach { $0.close() }
    }
    if group == "tabs" || group == "tools" {
        let every = [Tab.quick] + [.tools] + Tab.more
        let half = group == "tabs" ? every.prefix(every.count / 2) : every.suffix(every.count - every.count / 2)
        print("every page")
        Nearby.shared.alone = true
        Nearby.shared.port = 52000 + UInt16(getpid() % 900)
        Licenses.shared.change {
            $0 = [.init(app: "Sketch", email: "me@example.com", key: "ABCD-EFGH-1234"), .init(app: "Things", email: "", key: "K-99-20443")]
        }
        h.battery.start()
        h.sound.start()
        h.todos.value = [Todo(text: "Send the invoice"), Todo(text: "Book the studio", done: true)]
        Alerts.shared.fill([
            .init(app: "Messages", title: "Ann", body: "Are we still on for four?"),
            .init(app: "Slack", title: "Design team", body: "New comments on the homepage"),
            .init(app: "FaceTime", title: "Sam", body: "Missed call"),
        ])
        h.notes.value = [Note(text: "Launch ideas\nFree for everyone\nShort film"), Note(text: "Shopping")]
        h.snippets.value = [Snippet(trigger: ";mail", text: "hello@example.com"), Snippet(trigger: ";addr", text: "12 Sample Street")]
        h.stocks.symbols.value = ["AAPL", "BTC-USD"]
        h.stocks.refresh(force: true)
        h.script.value = "Hello and welcome.\nToday I want to show you something small that saves a lot of time."
        Prefs.d.set(true, forKey: "screenTime")
        UserDefaults.standard.set(true, forKey: "screenTime")
        h.screenTime.log.value = .init(day: Usage.key(Date()), apps: ["Figma": 7300, "Safari": 3100, "Mail": 900], clicks: 412)
        for i in 0..<7 {
            h.usage.book.value.days[Usage.key(Date().addingTimeInterval(Double(-i) * 86400))] = .init(
                input: 400_000 + i * 90_000, output: 60_000 * (7 - i), cached: 9_000_000)
        }
        for n in 0..<3 {
            h.terminal.run(["cd /usr/share", "echo Perch", "ls | head -5"][n])
            _ = wait { !h.terminal.running }
        }
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
        let i = IslandController(screen)
        i.island.pinned = true
        for t in half where t != .mirror {
            i.open(t)
            spin([.shortcuts, .devices, .stocks].contains(t) ? 3 : 0.7)
            check(i.panel.frame.size == i.island.size(.open, wing: 0), t.label)
            shot(i.panel, "tab-\(t.rawValue)")
        }
        i.beginSnap()
        spin(0.6)
        i.aimSnap(NSPoint(x: i.snapArea.midX, y: i.snapArea.midY))
        spin(0.6)
        check(i.island.zone == .full, "window places")
        shot(i.panel, "tab-snap")
        i.endSnap()
        spin(0.8)
        check(i.island.mode == .closed, "closes after placing")
        i.show(Toast(symbol: "calendar", title: "Call", link: URL(string: "https://example.com")))
        check(i.island.toast?.link != nil, "message with a link")
        i.close()
    }
    if group == "settings" {
        SettingsWindow.show()
        for p in Page.allCases {
            SettingsWindow.current!.contentViewController = NSHostingController(rootView: SettingsView(page: p))
            spin(0.6)
            shot(SettingsWindow.current!, "settings-\(p.rawValue)")
        }
        check(true, "settings pages")
    }
    if group == "search" {
        print("search")
        let p = Palette.shared
        p.show()
        _ = wait { !p.finder.results.isEmpty }
        spin(0.8)
        p.finder.query = "calc"
        check(p.finder.results.first?.title == "Calculator", "finds an app")
        spin(0.3)
        shot(p.panel!, "search")
        p.finder.query = "12*3"
        check(p.finder.results.first?.title == "36", "works out sums")
        p.finder.query = "left half"
        check(p.finder.results.first?.id == "snap-left", "finds window places")
        p.finder.query = "zzqxv"
        check(p.finder.results.map(\.id) == ["web"], "offers the web when nothing matches")
        p.finder.query = "timer 5"
        check(p.finder.results.first?.title == "Start a 5-minute timer", "offers a timer")
        check(p.key(125) && p.finder.picked == min(1, p.finder.results.count - 1) && p.key(126) && p.finder.picked == 0, "arrow keys")
        check(p.key(36) && h.timer.running && !p.panel!.isVisible, "return runs it and closes")
        h.timer.stop()

    }
    if group == "rest" {
        let fm = FileManager.default
        let dir = Files.dir.appendingPathComponent("work")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func picture(_ w: Int, _ h: Int, _ d: (CGContext) -> Void) -> CGImage {
            let c = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            d(c)
            return c.makeImage()!
        }
        func colour(_ i: CGImage, _ x: Int, _ y: Int) -> NSColor {
            NSBitmapImageRep(cgImage: i).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        }
        func size(_ u: URL) -> (Int, Int) {
            let i = try! FileActions.load(u, resize: nil).0
            return (i.width, i.height)
        }
        func soon<T>(_ s: TimeInterval = 12, _ f: @escaping () async -> T) -> T? {
            var r: T?
            Task { r = await f() }
            _ = wait(s) { r != nil }
            return r
        }

        print("files")
        let noisy = picture(1600, 900) { c in
            for i in 0..<30000 {
                c.setFillColor(
                    CGColor(
                        red: CGFloat(i * 37 % 255) / 255, green: CGFloat(i * 91 % 255) / 255, blue: CGFloat(i * 13 % 255) / 255, alpha: 1))
                c.fill(CGRect(x: i * 7919 % 1600, y: i * 104729 % 900, width: 9, height: 9))
            }
        }
        let photo = dir.appendingPathComponent("Beach.jpg")
        let dest = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(
            dest, noisy,
            [
                kCGImageDestinationLossyCompressionQuality: 0.95,
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 13.0, kCGImagePropertyGPSLatitudeRef: "N"],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Phone"],
            ] as CFDictionary)
        check(CGImageDestinationFinalize(dest), "sample photo")
        let src = FileActions.Source(photo)
        let whole = try! Data(contentsOf: photo)
        check(
            size(try! FileActions.resize(src, .longest(800), into: dir)) == (800, 450)
                && size(try! FileActions.resize(src, .scale(0.5), into: dir)) == (800, 450), "resizes")
        check(
            (try! FileActions.convert(src, to: .png, into: dir)).pathExtension == "png"
                && (try? FileActions.convert(src, to: .heic, into: dir)) != nil, "converts")
        let small = try! FileActions.compress(src, under: 200_000, into: dir)
        check(
            FileActions.fileSize(small) <= 200_000 && small != photo,
            "fits under a size: \(FileActions.fileSize(photo)) to \(FileActions.fileSize(small))")
        let bare = try! FileActions.removeDetails(src, into: dir)
        check(
            FileActions.privateDetails(photo).contains("location") && FileActions.privateDetails(bare).isEmpty && size(bare) == (1600, 900),
            "takes out where a photo was taken")
        let pdf = try! FileActions.pdf([src, .init(small)], into: dir, name: "Both")
        check(PDFDocument(url: pdf)?.pageCount == 2, "makes one PDF")
        check((try? Data(contentsOf: photo)) == whole, "the original never changes")
        let zip = try! FileActions.zip([src, .init(pdf)], into: dir, name: "a/b")
        check(
            zip.lastPathComponent == "a b.zip" && soon { await Shell.run("/usr/bin/unzip", ["-l", zip.path]) }!.out.contains("Beach.jpg"),
            "makes a ZIP")
        let tray = h.tray
        tray.clear()
        let a = dir.appendingPathComponent("1.txt")
        let b = dir.appendingPathComponent("2.txt")
        try! "a".write(to: a, atomically: true, encoding: .utf8)
        try! "b".write(to: b, atomically: true, encoding: .utf8)
        tray.add([a, b])
        FileJobs.shared.apply([a, b], "Plan")
        check(
            tray.files.map(\.lastPathComponent) == ["Plan 1.txt", "Plan 2.txt"] && !fm.fileExists(atPath: a.path),
            "renames many, and Files follows")
        do {
            try FileActions.rename([(tray.files[0], tray.files[1])])
            check(false, "won’t overwrite")
        } catch { check((try? String(contentsOf: tray.files[1], encoding: .utf8)) == "b", "renaming never overwrites a file") }
        tray.flush()
        try! fm.moveItem(at: tray.files[1], to: dir.appendingPathComponent("Moved.txt"))
        let again = Tray()
        check(
            again.files.map(\.lastPathComponent) == ["Plan 1.txt", "Moved.txt"],
            "remembered after quitting, even a file that moved: \(again.files.map(\.lastPathComponent))")
        tray.clear()
        check(tray.files.isEmpty && tray.cleared.count == 2, "cleared")
        tray.putBack()
        check(!tray.files.isEmpty && tray.cleared.isEmpty, "and put back")
        tray.clear()
        FileJobs.shared.each([photo], "Resizing") { s, _ in try FileActions.resize(s, .longest(300), into: dir) }
        check(wait { FileJobs.shared.busy == nil }, "jobs finish")

        print("dropped things")
        let board = NSPasteboard(name: .init("perch-tests-drop-\(getpid())"))
        func drop(_ f: (NSPasteboard) -> Void) -> [URL] {
            board.clearContents()
            f(board)
            return Intake.canRead(board) ? Intake.read(board) { _ in } : []
        }
        let link = drop {
            $0.setString("https://example.com/a?b=1", forType: .URL)
            $0.setString("Example/Page", forType: .init("public.url-name"))
        }
        let words = drop { $0.setString("Hello there\nfriend", forType: .string) }
        let pic = drop { $0.setData(NSBitmapImageRep(cgImage: noisy).representation(using: .png, properties: [:])!, forType: .png) }
        check(
            link.first?.lastPathComponent == "Example Page.webloc"
                && (try? String(contentsOf: link[0], encoding: .utf8))?.contains("https://example.com/a?b=1") == true,
            "a link becomes a link file")
        check(
            words.first?.pathExtension == "txt" && (try? String(contentsOf: words[0], encoding: .utf8)) == "Hello there\nfriend"
                && pic.first.map(size)! == (1600, 900), "text and pictures become files")
        check(
            drop { $0.writeObjects([photo as NSURL]) } == [photo.standardizedFileURL]
                || drop { $0.writeObjects([photo as NSURL]) }.first?.lastPathComponent == "Beach.jpg", "a file stays itself")
        check(
            drop {
                $0.setString("javascript:alert(1)", forType: .URL)
                $0.setString("javascript:alert(1)", forType: .string)
            }.first?.pathExtension == "txt", "odd links are only text")
        Intake.sweep(keeping: link)
        check(
            fm.fileExists(atPath: link[0].path) && !fm.fileExists(atPath: words[0].path) && fm.fileExists(atPath: photo.path),
            "tidies only what it made")
        board.releaseGlobally()
        var sh = ShakeDetector(level: 1)
        var hits = 0
        for i in 0..<60 { if sh.add(CGPoint(x: 100 + 60 * sin(Double(i) / 3), y: 5), at: Double(i) / 60) { hits += 1 } }
        var calm = ShakeDetector(level: 1)
        var none = 0
        for i in 0..<200 { if calm.add(CGPoint(x: Double(i) * 6, y: 5), at: Double(i) / 60) { none += 1 } }
        check(hits > 0 && none == 0, "a shake is a shake, a straight drag isn’t")
        check(
            Shelf.leaves(to: true, shake: nil) && Shelf.leaves(to: true, shake: true) && !Shelf.leaves(to: true, shake: false)
                && !Shelf.leaves(to: false, shake: nil) && !Shelf.leaves(to: false, shake: true),
            "leaves the shake to Holdall only while Holdall is open and uses it")
        tray.add([photo, pdf, small])
        Shelf.shared.show(at: NSPoint(x: 600, y: 500))
        check(wait { Shelf.shared.visible }, "opens beside the pointer")
        spin(2)
        shot(Shelf.shared.window!, "rest-shelf")
        Shelf.shared.close()
        do {
            let w = dir.appendingPathComponent("Inbox")
            try! fm.createDirectory(at: w, withIntermediateDirectories: true)
            tray.clear()
            FolderRules.shared.rules.value = [FolderRule(path: w.path, kind: .pdfs)]
            FolderRules.shared.update()
            spin(0.2)
            try! fm.copyItem(at: pdf, to: w.appendingPathComponent("In.pdf"))
            try! fm.copyItem(at: photo, to: w.appendingPathComponent("In.jpg"))
            check(wait { !tray.files.isEmpty }, "a watched folder fills Files")
            spin(0.8)
            check(tray.files.map(\.lastPathComponent) == ["In.pdf"], "only the chosen kind")
            FolderRules.shared.rules.value = []
            FolderRules.shared.update()
            tray.clear()
        }

        print("knock, taps and slides")
        func knocks(_ at: [Double], strength: Double = 0.2, long: Double = 0.02, quiet: Bool = true) -> [Int] {
            var f = KnockFinder(level: 1)
            var r: [Int] = []
            for i in 0..<750 {
                let t = Double(i) / 250
                let k = at.contains { t >= $0 && t < $0 + long }
                if let n = f.add(0.99 + (k ? (i % 2 == 0 ? strength : -strength) : 0.002 * sin(Double(i))), at: t + 100, quiet: quiet) {
                    r.append(n)
                }
            }
            return r
        }
        check(
            knocks([0.5]) == [1] && knocks([0.5, 0.8]) == [2] && knocks([0.5, 0.75, 1.0]) == [3],
            "one, two and three knocks: \(knocks([0.5])) \(knocks([0.5, 0.8])) \(knocks([0.5, 0.75, 1.0]))")
        check(
            knocks([]).isEmpty && knocks([0.5], long: 1).isEmpty && knocks([0.5, 0.8], quiet: false).isEmpty
                && knocks([0.5, 0.8], strength: 0.03).isEmpty && knocks([0.4, 0.65, 0.9, 1.15, 1.4]).isEmpty,
            "stillness, carrying, typing, small bumps and drumming don’t count")
        var tc = TapCount()
        for t in [1.0, 1.3] {
            tc.change(pressed: true, alone: true, at: t)
            tc.change(pressed: false, alone: true, at: t + 0.08)
        }
        check(tc.done(at: 1.5) == nil && tc.done(at: 1.9) == 2, "two taps of a key")
        tc.change(pressed: true, alone: true, at: 5)
        tc.other()
        tc.change(pressed: false, alone: false, at: 5.1)
        check(tc.done(at: 6) == nil, "a shortcut isn’t a tap")
        func slide(_ p: [(Float, Float)]) -> Float {
            var e = EdgeSlide()
            var s: Float = 0
            for (x, y) in p { if let r = e.add(1, x, y) { s += r.1 } }
            return s
        }
        check(
            abs(slide((0...20).map { (0.99, 0.2 + Float($0) * 0.02) }) - 0.34) < 0.05
                && slide((0...20).map { (0.5, 0.2 + Float($0) * 0.02) }) == 0
                && slide((0...20).map { (0.99 - Float($0) * 0.03, 0.3 + Float($0) * 0.01) }) == 0,
            "only a slide that starts on the edge and follows it")
        var two = EdgeSlide()
        _ = two.add(1, 0.99, 0.2)
        _ = two.add(1, 0.99, 0.3)
        check(two.add(2, 0.99, 0.4) == nil && two.active == nil, "a second finger ends it")
        if Knock.Reader.present {
            let r = Knock.Reader(level: 1) { _ in }
            r?.start()
            check(wait(4) { (r?.readings ?? 0) > 100 }, "the motion sensor answers")
            r?.stop()
            spin(0.5)
            let n = r?.readings
            spin(1)
            check(r?.readings == n, "and is switched off again")
        }

        print("magnifier and displays")
        let quad = picture(400, 200) { c in
            c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        }
        let part = Magnifier.part(NSPoint(x: 100, y: 50), in: NSRect(x: 0, y: 0, width: 200, height: 100), scale: 2, zoom: 4)
        let big = Magnifier.enlarge(CIImage(cgImage: quad), part, to: 480)
        let lens = CIContext().createCGImage(big, from: CGRect(x: 0, y: 0, width: 480, height: 480))!
        check(
            part == CGRect(x: 140, y: 40, width: 120, height: 120) && colour(lens, 200, 240).greenComponent < 0.2
                && colour(lens, 280, 240).greenComponent > 0.8 && colour(lens, 234, 240).greenComponent < 0.35
                && colour(lens, 246, 240).greenComponent > 0.65, "the pointer is in the middle and edges stay sharp")
        check(Tone.scaled([0, 0.5, 1], 0.5) == [0, 0.25, 0.5] && Tone.scaled([1], 5) == [2], "brightness is kept within limits")
        check(
            !Tone.displays().isEmpty,
            "\(Tone.displays().map { "\($0.extra ? "can" : "can’t") go brighter, \(Tone.rates($0.id).map(\.hz)) Hz" })")
        if let e = NSScreen.screens.first(where: { $0.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5 }) {
            let b0 = e.maximumExtendedDynamicRangeColorComponentValue
            Tone.shared.setBoost(0.01)
            let up = wait(6) {
                while let v = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(v)
                }
                return e.maximumExtendedDynamicRangeColorComponentValue > 1.05
            }
            print("  headroom \(b0) to \(e.maximumExtendedDynamicRangeColorComponentValue)")
            check(up, "the brighter range opens")
            Tone.shared.reset()
            check(Tone.shared.boost == 0, "back to normal")
        }

        print("vpn and xcode")
        check(
            VPN.parse("Available:\n* (Connected)      A1 VPN (net.x) \"Work \" [VPN:x]\n* (Disconnected)   B2 VPN \"Home\" [VPN:y]") == [
                "Work "
            ], "finds the connected VPN")
        let dd = dir.appendingPathComponent("DD/App-x/Logs/Build")
        try! fm.createDirectory(at: dd, withIntermediateDirectories: true)
        let now = Date().timeIntervalSinceReferenceDate + 5
        func log(_ id: String, _ e: Int, _ end: Double) -> [String: Any] {
            [
                id: [
                    "schemeIdentifier-schemeName": "Shop", "timeStartedRecording": end - 12, "timeStoppedRecording": end,
                    "primaryObservable": ["highLevelStatus": e > 0 ? "E" : "W", "totalNumberOfErrors": e, "totalNumberOfWarnings": 1],
                ]
            ]
        }
        func builds(_ l: [String: Any]) {
            try! PropertyListSerialization.data(fromPropertyList: ["logs": l], format: .xml, options: 0).write(
                to: dd.appendingPathComponent("LogStoreManifest.plist"))
        }
        var said: [Builds.Result] = []
        builds(log("a", 0, now))
        Builds.shared.check(dir.appendingPathComponent("DD")) { said.append($0) }
        Builds.shared.check(dir.appendingPathComponent("DD")) { said.append($0) }
        spin(1.1)
        builds(log("a", 0, now).merging(log("b", 2, now + 20)) { x, _ in x })
        Builds.shared.check(dir.appendingPathComponent("DD")) { said.append($0) }
        check(
            said.map(\.id) == ["a", "b"] && Builds.toast(said[0]).title == "Shop is built"
                && Builds.toast(said[1]).detail == "2 errors, 1 warning, 12 s",
            "each build is told once: \(said.map { Builds.toast($0).detail ?? "" })")
        let fake = dir.appendingPathComponent("bin")
        try! fm.createDirectory(at: fake, withIntermediateDirectories: true)
        try! "#!/bin/sh\necho \"$@\"\n".write(to: fake.appendingPathComponent("open"), atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.appendingPathComponent("open").path)
        let sh1 = soon {
            await Shell.run(
                "/bin/zsh",
                [
                    "-fc",
                    "path=(\(fake.path.replacingOccurrences(of: " ", with: "\\ ")) $path); \(LongCommands.line)\nperch_start 'make all; rm x'; SECONDS=$((SECONDS+15)); false; perch_end; perch_start ls; perch_end; echo end",
                ])
        }!.out
        check(
            sh1.contains("perch://show?title=Failed%3A%20make&detail=After%2015%20seconds") && sh1.split(separator: "\n").count == 2,
            "long Terminal commands: \(sh1)")

    }
    if group == "routine" {
        print("reading a list")
        let list = """
            Time\tWhat
            7:30 am\tOpen the shop. Lights on.
            | 7:45 am | Tablet for the cat, in its food. (keep reminding) |
            9:15 – 10:00 am  Water the plants, post.
            10:00 am - Stocktake (weekdays)
            10:30 am – 1:00 pm\tInventory. Rest your eyes 5 minutes every hour.
            11:30 am
            Cup of tea.
            1:30 pm  20–30 minute walk.
            2:00 – 5:00 pm  Deliveries.
            19:30 Dinner (quiet)
            11:30\u{202f}PM  Sleep
            """
        let read = RoutineText.read(list)
        let s = read.steps
        check(
            read.bad.isEmpty && s.map(\.start) == [450, 465, 555, 600, 630, 690, 810, 840, 1170, 1410]
                && s.map(\.end) == [nil, nil, 600, nil, 780, nil, nil, 1020, nil, nil],
            "reads times and ranges \(s.map(\.start)) \(read.bad)")
        check(
            s[1].text == "Tablet for the cat, in its food." && s[1].insist && s[3].days == .weekdays && s[8].quiet
                && s[5].text == "Cup of tea."
                && s[6].text == "20–30 minute walk.", "reads the text and what stands in brackets")
        check(
            s[4].nudge.map { $0.every == 60 && $0.text == "Rest your eyes 5 minutes" } == true && s[4].title == "Inventory"
                && s[0].nudge == nil && s[0].title == "Open the shop. Lights on", "something to repeat inside a block")
        let back = RoutineText.read(RoutineText.write(s))
        check(
            RoutineText.write(back.steps) == RoutineText.write(s) && back.steps.map(\.start) == s.map(\.start), "writes the same list back")
        check(
            RoutineText.read("7:30 am  A\n2 eggs\n25:00 B\n13:00 pm C\n3 pm – 1 pm  D\n9 am").bad.count == 5
                && RoutineText.read("10:30 – 1:00 pm Work").steps.first?.start == 630
                && RoutineText.read("9am Go").steps.first?.start == 540
                && RoutineText.read("12:00 am X\n12:15 pm Y").steps.map(\.start) == [0, 735], "says which lines it can’t read")
        check(
            s[3].on(2) && !s[3].on(1) && !s[3].on(7) && s[0].on(7) && Step(start: 0, text: "x", days: .weekends).on(7)
                && !Step(start: 0, text: "x", days: .weekends).on(4), "weekdays and weekends")
        check(
            [
                "Tablet for the cat, in its food", "Lunch, then a vitamin", "Work on the report", "20–30 minute walk", "Gym class",
                "Something",
            ]
            .map(
                Due.symbol) == ["pills.fill", "fork.knife", "laptopcomputer", "figure.walk", "dumbbell.fill", "checkmark"],
            "a fitting picture")
        var other = RoutineText.read("7:40 am  Open the shop. Lights on.\n7:45 am  Tablet for the cat\n8 am  New").steps
        other = RoutineText.merge(other, into: s)
        check(
            other[0].id == s[0].id && other[1].id == s[1].id && !s.contains { $0.id == other[2].id }, "an edited line stays the same thing")

        print("through the day")
        let r = Routine()
        var at = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 7, minute: 0))!  // a Wednesday
        var here = true
        var idle = 0.0
        r.now = { at }
        r.here = { here }
        r.idle = { idle }
        Prefs.d.set(false, forKey: "routineSound")
        func go(_ h: Int, _ m: Int) {
            at = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: at)!
            r.tick()
        }
        func ids() -> [String] { r.card.map(\.text) }
        r.save(s)
        go(7, 0)
        check(r.card.isEmpty && r.next?.title == "Open the shop. Lights on", "nothing before its time")
        go(7, 30)
        check(ids() == ["Open the shop. Lights on"], "says it on time")
        r.answer(r.card, "done")
        go(7, 31)
        check(r.card.isEmpty && r.done == 1, "answered once, not said again")
        go(7, 45)
        r.later(r.card)
        go(7, 50)
        let quiet = r.card.isEmpty
        go(7, 56)
        check(quiet && ids() == ["Tablet for the cat, in its food"], "comes back after ten minutes")
        r.putAway()
        go(8, 7)
        check(ids().count == 1, "something important comes back when it’s ignored")
        r.answer(r.card, "done")
        here = false
        go(9, 20)
        go(10, 5)
        check(r.card.isEmpty, "waits while the screen is locked")
        here = true
        go(10, 6)
        check(ids() == ["Water the plants, post", "Stocktake"], "then says all of it together")
        for i in 1...30 {
            at = at.addingTimeInterval(1)
            idle = 100
            r.tick()
            if i == 30 { check(r.card.count == 2, "stays while nobody touches the Mac") }
        }
        idle = 0
        for _ in 1...62 {
            at = at.addingTimeInterval(1)
            r.tick()
        }
        check(r.card.isEmpty, "goes away by itself after a minute")
        go(10, 30)
        r.answer(r.card, "done")
        go(11, 30)
        check(Set(ids()) == ["Rest your eyes 5 minutes", "Cup of tea"], "two things at the same time \(ids())")
        r.answer(r.card, "done")
        go(12, 50)
        check(r.card.isEmpty, "an old nudge isn’t repeated")
        go(19, 31)
        check(!ids().contains("Dinner"), "no reminder for the quiet one")
        r.putAway()
        check(
            r.done == 4 && r.list.count == 10 && abs((r.week.last?.part ?? 0) - 0.4) < 0.01,
            "counts the day \(r.done) \(r.week.last?.part ?? -1)")
        at = at.addingTimeInterval(86400 * 3)
        go(8, 0)
        check(r.done == 0 && r.list.count == 9 && ids().count == 2, "a new day starts empty, without the weekday things")
        r.putAway()
        var gone = r.steps.value
        gone.removeAll { $0.text == "Dinner" }
        gone.append(Step(start: 420, text: "Added late"))
        r.save(gone)
        go(8, 1)
        check(!ids().contains("Added late"), "adding something for earlier doesn’t set it off")

        print("todoist")
        let td = Todoist.shared
        check(
            Todoist.moment("2026-12-22T10:05:00.000000").at == 605 && Todoist.moment("2026-12-22").at == nil
                && Todoist.moment("2026-12-22T10:05:00Z").at != nil, "times of tasks")
        at = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 9, minute: 0))!
        let server = PretendTodoist(today: "2026-12-23", tomorrow: "2026-12-24", minute: 540)
        _ = wait(4) { server.port != 0 }
        Todoist.root = "http://127.0.0.1:\(server.port)"
        let mine = server.add("stocktake", "2026-12-23T10:00:00", repeats: true)
        let once = server.add("Call the bank", "2026-12-23T08:55:00", repeats: false)
        r.days.value = [:]
        r.save(Array(s.prefix(5)))
        td.connect("pretend")
        _ = wait(5) { td.items.count == 2 }
        check(td.items.count == 2 && td.items.contains { $0.id == mine && $0.repeats && $0.at == 600 }, "reads every page")
        func finish(_ f: @escaping () async -> Void) {
            var d = false
            Task { @MainActor in
                await f()
                d = true
            }
            _ = wait(10) { d }
        }
        server.fail = [s[4].text]
        finish { await r.addToTodoist() }
        check(r.unsent == 1 && r.note != nil, "says so when Todoist refuses one")
        server.fail = []
        finish { await r.addToTodoist() }
        let sent = server.locked { $0 }
        check(
            r.unsent == 0 && r.note == nil && sent.count == 6 && server.projects == ["Daily Routine"] && r.steps.value[3].todoist == mine
                && sent.filter { $0["project_id"] as? String == "p0" }.count == 4, "adds each thing once, and joins the one that was there")
        check(
            Todoist.fields(s[3])["due_string"] as? String == "every weekday at 10:00"
                && Todoist.fields(s[0])["due_string"] as? String == "every day at 07:30", "every day at the right time")
        td.refresh()
        _ = wait(5) { td.items.count == 6 }
        r.hear(td.items)
        check(r.done == 0, "a first day that is tomorrow doesn’t count as done")
        let first = r.steps.value[0].todoist!
        let plan = r.steps.value[2].todoist!
        r.mark(r.steps.value[0], "done")
        r.mark(r.steps.value[2], "done")
        r.push()
        _ = wait(5) { server.due(plan).hasPrefix("2026-12-24") }
        spin(0.4)
        r.mark(r.steps.value[2], nil)
        r.mark(r.steps.value[2], "done")
        r.push()
        spin(0.6)
        check(
            server.due(plan).hasPrefix("2026-12-24") && server.log.filter { $0 == "POST /tasks/\(plan)/close" }.count == 1
                && !server.log.contains("POST /tasks/\(first)/close"), "ticks it there once, and never skips a day")
        server.locked { t in
            let i = t.firstIndex { $0["id"] as? String == mine }!
            t[i]["due"] = ["date": "2026-12-24T10:00:00", "is_recurring": true]
        }
        td.refresh()
        _ = wait(5) { td.items.first { $0.id == mine }?.due == "2026-12-24" }
        r.hear(td.items)
        check(r.state(r.steps.value[3]) == "done", "finished on the phone, ticked here")
        r.set(r.steps.value[4]) { $0.start = 660 }
        _ = wait(5) { server.due(r.steps.value[4].todoist!).hasSuffix("11:00:00") }
        check(server.due(r.steps.value[4].todoist!).hasSuffix("11:00:00"), "a new time goes there too")
        r.tick()
        check(ids().last == "Call the bank" && ids().count == 2, "reminds of a task that is only in Todoist \(ids())")
        r.answer(r.card, "done")
        _ = wait(5) { server.log.contains("POST /tasks/\(once)/close") }
        check(server.log.contains("POST /tasks/\(once)/close"), "and finishes it there")
        td.forget()

        print("on screen")
        let x = Routine.shared
        x.now = { at }
        x.here = { true }
        x.idle = { 0 }
        at = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 7, minute: 0))!
        x.save(s)
        Prefs.d.set(true, forKey: "allDisplays")
        Islands.shared.rebuild()
        if let i = Islands.shared.active {
            spin(0.7)
            Away.shared.apps.value = ["test.app"]
            Away.shared.apply("test.app")
            check(i.panel.alphaValue == 0, "hidden in a chosen app")
            at = Calendar.current.date(bySettingHour: 7, minute: 45, second: 0, of: at)!
            x.mark(x.steps.value[0], "done")
            x.tick()
            spin(0.8)
            check(
                i.island.mode == .toast && i.panel.alphaValue == 1 && !i.panel.ignoresMouseEvents
                    && i.panel.collectionBehavior.contains(.fullScreenAuxiliary), "a reminder is seen there all the same")
            shot(i.panel, "routine-one")
            i.show(Toast(symbol: "speaker.wave.2.fill", title: "Volume", level: 0.5), for: 0.3)
            spin(0.5)
            let volume = i.island.toast?.level != nil
            _ = wait(4) { i.island.toast?.due.isEmpty == false && i.island.mode == .toast }
            x.tick()
            check(volume && x.onScreen, "comes back after the volume was shown")
            check(Escape.needed && Escape.press() && !x.onScreen, "Esc puts it away")
            spin(1.3)
            Away.shared.apply("test.app")
            check(!i.lifted && i.panel.alphaValue == 0 && !i.panel.collectionBehavior.contains(.fullScreenAuxiliary), "then it hides again")
            Away.shared.apps.value = []
            Away.shared.apply("test.app")
            at = Calendar.current.date(bySettingHour: 11, minute: 30, second: 0, of: at)!
            x.tick()
            spin(0.8)
            check(x.card.count >= 4, "several at once")
            shot(i.panel, "routine-many")
            i.open(.routine)
            i.island.pinned = true
            x.tick()
            spin(0.9)
            check(x.card.isEmpty, "opening the list is an answer")
            shot(i.panel, "routine-list")
            i.open(.home)
            spin(0.9)
            shot(i.panel, "routine-home")
            i.close(animated: false)
            spin(0.7)
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 676, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.contentView = NSHostingView(rootView: RoutineTab(editing: true).foregroundStyle(.white).padding(12))
            w.orderFrontRegardless()
            spin(0.5)
            shot(w, "routine-edit")
            w.close()
        }
        Islands.shared.all.forEach { $0.close() }
        x.save([])
    }
    if group == "medicine" {
        print("medicines")
        let m = Medicines()
        var at = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 7, minute: 0))!  // a Monday
        func go(_ h: Int, _ mi: Int, days: Int = 0) {
            at = Calendar.current.date(
                bySettingHour: h, minute: mi, second: 0, of: Calendar.current.date(byAdding: .day, value: days, to: at)!)!
        }
        let breakfast = Step(start: 510, text: "Breakfast")
        let walk = Step(start: 600, text: "Walk", days: .weekdays)
        var plan = [breakfast, walk]
        var ticked: [UUID] = []
        m.now = { at }
        m.steps = { plan }
        m.onLine = { ticked.append($0.id) }
        func get(_ n: String) -> Medicine { m.list.value.first { $0.name == n }! }
        func dues() -> [String] { m.due().map { "\($0.text) \($0.at)" }.sorted() }
        var a = m.new()
        a.name = "Alpha"
        a.detail = "with food"
        a.times = [1200, 480]
        a.left = 10
        m.save(a)
        var b = m.new()
        b.name = "Beta"
        b.unit = .ml
        b.each = 2.5
        b.times = []
        b.lines = [breakfast.id]
        m.save(b)
        var n = m.new()
        n.name = "Needed"
        n.times = []
        n.apart = 4
        n.left = 6
        m.save(n)
        check(
            m.lines.map { "\($0.medicine.name) \($0.slot.at)" } == ["Alpha 480", "Beta 510", "Alpha 1200"] && dues().isEmpty,
            "today’s times in order")
        check(
            get("Beta").amount == "2.5 ml" && get("Alpha").about == "1 tablet, with food"
                && Medicine.Unit.drop.text(2) == "2 drops" && Medicine.Unit.tablet.text(0.5) == "0.5 tablet", "how much, in words")
        go(8, 1)
        check(dues() == ["Alpha 480"] && m.due()[0].insist && m.due()[0].detail == "1 tablet, with food", "due at its time")
        Prefs.d.set(false, forKey: "medicineNames")
        check(m.due()[0].text == "Time for your medicine" && m.due()[0].detail == nil, "names can stay hidden")
        Prefs.d.removeObject(forKey: "medicineNames")
        m.answer(m.due()[0], "done")
        check(dues().isEmpty && get("Alpha").left == 9 && m.lines[0].dose?.state == .taken, "taken, and one less is left")
        m.record(get("Alpha"), m.lines[0].slot, nil)
        check(dues().count == 1 && get("Alpha").left == 10, "taking the tick away puts it back")
        m.answer(m.due()[0], "skipped")
        check(dues().isEmpty && get("Alpha").left == 10, "a skipped one stays in the box")
        m.record(get("Alpha"), m.lines[0].slot, .taken)
        go(8, 40)
        check(dues().isEmpty && m.with(breakfast.id) == "Beta, 2.5 ml", "one that goes with the routine is said there")
        m.follow(breakfast, "done")
        check(m.lines[1].dose?.state == .taken && ticked == [breakfast.id], "ticking the line takes it")
        m.follow(breakfast, nil)
        check(m.lines[1].dose == nil, "and opening the line again undoes it")
        m.record(get("Beta"), m.lines[1].slot, .taken)
        check(ticked.count == 2, "taking it ticks the line")

        print("when needed")
        m.take(get("Needed"))
        go(10, 0)
        check(m.wait(get("Needed")).map { Clock.minute($0) == 760 } == true && get("Needed").left == 5, "says how long to wait")
        go(12, 41)
        check(m.wait(get("Needed")) == nil && !m.low(get("Needed")), "until the hours are over")
        m.take(get("Needed"))
        m.take(get("Needed"))
        check(m.low(get("Needed")) && m.out(get("Needed")) == nil, "and when only a few are left")

        print("changes")
        a = get("Alpha")
        a.times = [540, 1200]
        m.save(a)
        go(12, 50)
        check(dues().isEmpty && m.lines.first { $0.slot.at == 540 }?.dose?.state == .taken, "a changed time doesn’t ask twice")
        plan = [walk]
        m.dropped([breakfast])
        check(
            get("Beta").times == [510] && get("Beta").lines.isEmpty && dues().isEmpty
                && m.lines.first { $0.medicine.name == "Beta" }?.dose?.state == .taken, "a deleted line leaves its time behind")
        go(23, 0)
        check(dues() == ["Alpha 1200"], "still open late in the evening")
        go(0, 5, days: 1)
        m.settle()
        check(dues().isEmpty, "not hours after midnight \(dues())")
        a = get("Alpha")
        a.times = [540, 1410]
        m.save(a)
        go(0, 10, days: 1)
        m.settle()
        check(dues() == ["Alpha 1410"], "a late one can still be answered after midnight \(dues())")
        m.answer(m.due()[0], "done")
        check(m.doses.value.last?.day == "2026-12-22" && dues().isEmpty, "and counts for the day before")
        go(9, 30, days: 2)
        m.settle()
        let missed = m.doses.value.filter { $0.state == .missed }.map { "\($0.day) \($0.due!)" }.sorted()
        check(
            missed == [
                "2026-12-21 1200", "2026-12-22 510", "2026-12-22 540", "2026-12-23 1410", "2026-12-23 510", "2026-12-23 540",
                "2026-12-24 1410", "2026-12-24 510", "2026-12-24 540",
            ], "days without an answer are on record \(missed)")
        m.settle()
        check(m.doses.value.filter { $0.state == .missed }.count == 9, "only once")
        let one = m.doses.value.first { $0.state == .missed && $0.due == 1200 }!
        let left = get("Alpha").left!
        m.correct(one, .taken)
        check(get("Alpha").left == left - 1 && m.past(7).first { $0.medicine.name == "Alpha" }?.taken == 3, "a record can be corrected")

        print("running out")
        var w = m.new()
        w.name = "Weekly"
        w.days = [Calendar.current.component(.weekday, from: at)]
        w.times = [600]
        w.left = 3
        m.save(w)
        check(m.out(get("Weekly")).map { $0.n == 21 } == true && !m.low(get("Weekly")), "counts by the plan")
        m.record(get("Weekly"), m.lines.first { $0.medicine.name == "Weekly" }!.slot, .taken)
        go(9, 0, days: 1)
        check(
            m.next(get("Weekly")).map { Usage.key($0) } == "2027-01-01", "knows the next day \(String(describing: m.next(get("Weekly"))))")
        w = get("Weekly")
        w.left = 0
        m.save(w)
        check(m.low(get("Weekly")) && m.rest(get("Weekly")) == "None left", "says when none are left")
        m.add(30, to: get("Weekly"))
        check(get("Weekly").left == 30 && !m.low(get("Weekly")), "a new box")
        var c = m.new()
        c.name = "Course"
        c.times = [1080]
        c.last = Usage.key(Calendar.current.date(byAdding: .day, value: 1, to: at)!)
        c.left = 2
        m.save(c)
        check(m.out(get("Course")) == nil && !m.low(get("Course")), "enough to the last day is enough")
        go(19, 0, days: 2)
        check(!m.current(get("Course")) && !dues().contains { $0.hasPrefix("Course") }, "over after its last day")
        m.stop(get("Beta"))
        check(
            !dues().contains { $0.hasPrefix("Beta") } && m.past(30).contains { $0.medicine.name == "Beta" },
            "stopped, with its history kept")
        m.resume(get("Beta"))
        check(m.current(get("Beta")) && !dues().contains { $0.hasPrefix("Beta") }, "taken up again from now on")
        m.delete(get("Course"))
        check(!m.list.value.contains { $0.name == "Course" } && !m.doses.value.contains { $0.medicine == c.id }, "deleted with its history")
        check(
            MedicineForm.number("12,5") == 12.5 && MedicineForm.number(" 30 ") == 30 && MedicineForm.number("many") == nil
                && MedicineForm.number("-1") == nil, "reads numbers")

        print("on paper")
        for i in 0..<14 {
            m.doses.value.append(
                Dose(medicine: get("Needed").id, day: Usage.key(at), state: .taken, at: at.addingTimeInterval(Double(-i) * 60), amount: 1))
        }
        for i in 0..<60 {
            let d = at.addingTimeInterval(Double(-i) * 40000)
            m.doses.value.append(
                Dose(
                    medicine: get("Alpha").id, day: Usage.key(d), slot: "x\(i)", due: 540, state: i % 9 == 0 ? .missed : .taken, at: d,
                    amount: 1))
        }
        let pdf = out.appendingPathComponent("medicine.pdf")
        let rows = m.past(30)
        let count = rows.flatMap(\.doses).count
        check(MedicineReport.write(rows, 30, to: pdf, now: at), "writes a PDF")
        if let d = PDFDocument(url: pdf) {
            let t = d.string ?? ""
            check(
                d.pageCount > 1 && t.contains("Medicine history") && t.contains("Alpha") && t.contains("No record")
                    && t.components(separatedBy: "2026").count > count, "with every entry, on \(d.pageCount) pages")
            for i in 0..<min(2, d.pageCount) {
                let p = d.page(at: i)!.thumbnail(of: NSSize(width: 1190, height: 1684), for: .mediaBox)
                try? NSBitmapImageRep(data: p.tiffRepresentation!)?.representation(using: .png, properties: [:])?.write(
                    to: out.appendingPathComponent("medicine-page\(i + 1).png"))
            }
        }

        print("understanding a sentence")
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10, minute: 30))!  // a Wednesday
        func r(_ s: String) -> String {
            let e = When.read(s, now: now)
            return [e.title, e.day.map(Usage.key) ?? "-", e.minute.map { String(format: "%02d:%02d", $0 / 60, $0 % 60) } ?? "-"]
                .joined(separator: "|") + (e.again.map { "|" + $0.words } ?? "") + (e.urgent > 1 ? "|u\(e.urgent)" : "")
                + (e.list.map { "|#" + $0 } ?? "")
        }
        for (s, x) in [
            ("Call the bank tomorrow 4pm", "Call the bank|2026-12-24|16:00"),
            ("tomorrow at 4 call the bank", "call the bank|2026-12-24|16:00"),
            ("Call the bank at 4 tomorrow", "Call the bank|2026-12-24|16:00"),
            ("Lunch with Sam fri 1pm", "Lunch with Sam|2026-12-25|13:00"),
            ("Send invoice on Friday", "Send invoice|2026-12-25|-"), ("Dentist next friday 10:30", "Dentist|2027-01-01|10:30"),
            ("Pay rent every month", "Pay rent|2026-12-23|-|every month"),
            ("Pay rent on the 1st every month", "Pay rent|2027-01-01|-|every month"),
            ("Stocktake every weekday at 10am", "Stocktake|2026-12-24|10:00|every weekday"),
            ("Gym every mon, wed and fri at 7am", "Gym|2026-12-25|07:00|every mon, wed, fri"),
            ("Water plants every 3 days", "Water plants|2026-12-23|-|every 3 days"),
            ("Trash every other week", "Trash|2026-12-23|-|every 2 weeks"), ("Stretch in 20 minutes", "Stretch|2026-12-23|10:50"),
            ("Check oven in half an hour", "Check oven|2026-12-23|11:00"), ("Renew passport in 2 weeks", "Renew passport|2027-01-06|-"),
            ("Book flights 12 January", "Book flights|2027-01-12|-"), ("Book flights Jan 12, 2028", "Book flights|2028-01-12|-"),
            ("Party on 31st of December at 9pm", "Party|2026-12-31|21:00"), ("Report 2027-02-03", "Report|2027-02-03|-"),
            ("Movie tonight", "Movie|2026-12-23|20:00"), ("Dinner tonight at 9", "Dinner|2026-12-23|21:00"),
            ("Run tomorrow morning", "Run|2026-12-24|09:00"), ("Walk in the evening", "Walk|2026-12-23|19:00"),
            ("Call mom at 9am", "Call mom|2026-12-24|09:00"), ("Lunch at noon", "Lunch|2026-12-23|12:00"),
            ("Meeting tomorrow 2-3pm", "Meeting|2026-12-24|14:00"), ("Meeting friday 16:30", "Meeting|2026-12-25|16:30"),
            ("Remind me to buy milk today", "buy milk|2026-12-23|-"), ("Plan trip next week", "Plan trip|2026-12-28|-"),
            ("Clean desk this weekend", "Clean desk|2026-12-26|-"), ("Ship it day after tomorrow", "Ship it|2026-12-25|-"),
            ("Fix the login tomorrow p1", "Fix the login|2026-12-24|-|u4"), ("Email Kim #Work today !!", "Email Kim|2026-12-23|-|u3|#Work"),
            // What looks like a date and isn’t one stays.
            ("Buy sun cream", "Buy sun cream|-|-"), ("Buy 2 eggs", "Buy 2 eggs|-|-"), ("Read 1984", "Read 1984|-|-"),
            ("Pay $4.50 to Ana", "Pay $4.50 to Ana|-|-"), ("Meet at 4 Main Street", "Meet at 4 Main Street|-|-"),
            ("Ask if I may leave", "Ask if I may leave|-|-"), ("Finish the monthly report", "Finish the monthly report|-|-"),
            ("Update to 2.10", "Update to 2.10|-|-"), ("Save 20% on shoes", "Save 20% on shoes|-|-"),
            ("Fix issue #42", "Fix issue #42|-|-"),
            ("Watch “Tomorrow Never Dies” friday", "Watch “Tomorrow Never Dies”|2026-12-25|-"), ("tomorrow 4pm", "|2026-12-24|16:00"),
            ("Party 30 February", "Party|-|-"), ("", "|-|-"),
        ] { check(r(s) == x, "“\(s)” is \(r(s))" + (r(s) == x ? "" : ", not \(x)")) }
        check(
            Again(unit: .month).next(now, after: now.addingTimeInterval(86400 * 70))
                == Calendar.current.date(byAdding: .month, value: 3, to: now)
                && Usage.key(Again(unit: .week, on: [2, 4]).next(now, after: now)) == "2026-12-28",
            "the next time of something that repeats")
        let rule = Again(unit: .week, on: [2, 4]).rule
        check(
            rule.frequency == .weekly && rule.daysOfTheWeek?.count == 2 && Again(unit: .day, every: 3).rule.interval == 3,
            "repeats in Reminders")
        let store = EKEventStore()
        let rem = Reminders.make(When.read("Pay rent on the 1st at 9am every month p1", now: now), in: store, known: true)
        check(
            rem.title == "Pay rent" && rem.dueDateComponents?.day == 1 && rem.dueDateComponents?.hour == 9 && rem.alarms?.count == 1
                && rem.recurrenceRules?.count == 1 && rem.priority == 1, "rings at the right time in Reminders")

        print("quick add")
        func finish(_ f: @escaping () async -> Void) {
            var d = false
            Task { @MainActor in
                await f()
                d = true
            }
            _ = wait(10) { d }
        }
        let q = QuickAdd.shared
        let h = Hub.shared
        h.todos.value = []
        check(q.place == .todo && !q.ready(.todoist), "works without any account")
        finish { await q.save(When.read("Call the bank tomorrow 4pm")).value }
        check(
            h.todos.value.first.map { $0.text == "Call the bank" && $0.timed == true && $0.due != nil && $0.when != nil } == true,
            "keeps it here")
        finish { await q.save(When.read("Water the plants every 2 days")).value }
        let was = h.todos.value[0].due!
        Todo.tick(h.todos.value[0].id)
        check(
            !h.todos.value[0].done && h.todos.value[0].due! == Calendar.current.date(byAdding: .day, value: 2, to: was),
            "something that repeats moves on")
        let old = try? JSONDecoder().decode([Todo].self, from: Data(#"[{"id":"\#(UUID().uuidString)","text":"Old","done":false}]"#.utf8))
        check(old?.first?.text == "Old", "reads lists from before")
        let server = PretendTodoist(today: "2026-12-23", tomorrow: "2026-12-24", minute: 540)
        _ = wait(4) { server.port != 0 }
        Todoist.root = "http://127.0.0.1:\(server.port)"
        let td = Todoist.shared
        td.connect("pretend")
        finish { _ = await td.project("Side Work") }
        check(q.place == .todoist, "Todoist once it’s connected")
        finish { await q.save(When.read("Email Kim #sidework p1 friday 10am", now: now)).value }
        finish { await q.save(When.read("Gym every mon and wed at 7am #nowhere", now: now)).value }
        let sent = server.locked { $0 }
        check(
            sent.count == 2 && sent[0]["content"] as? String == "Email Kim" && sent[0]["project_id"] as? String == "p0"
                && (sent[0]["due"] as? [String: Any])?["date"] as? String == "2026-12-25T10:00:00", "goes to the right project and time")
        check(
            sent.last?["content"] as? String == "Gym #nowhere"
                && Todoist.fields(When.read("Gym every mon and wed at 7am", now: now))["due_string"] as? String
                    == "every mon, wed at 07:00 starting 28 Dec 2026",
            "an unknown project stays in the text")
        check(Todoist.fields(Entry(title: "x"))["due_string"] == nil, "no date when there is none")
        server.fail = ["Lost"]
        let before = h.todos.value.count
        finish { await q.save(When.read("Lost")).value }
        check(h.todos.value.count == before + 1 && h.todos.value[0].text == "Lost", "nothing is lost when Todoist doesn’t answer")
        finish { check(await td.remove(sent[0]["id"] as! String), "can be undone") }
        check(server.locked { $0.count } == 1, "and is gone there")
        td.forget()

        print("on screen")
        let rt = Routine()
        rt.medicines = m
        rt.now = { at }
        rt.here = { true }
        rt.idle = { 0 }
        Prefs.d.set(false, forKey: "routineSound")
        h.todos.value = [
            Todo(
                text: "Call the bank", due: Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: at.addingTimeInterval(86400)),
                timed: true)
        ]
        m.list.value.removeAll { $0.name == "Beta" || $0.name == "Weekly" }
        a = get("Alpha")
        a.times = [540]
        a.left = 40
        m.save(a)
        go(8, 1, days: 1)
        check(rt.due().map(\.text) == ["Call the bank"], "a to-do with a time is said too \(rt.due().map(\.text))")
        Islands.shared.rebuild()
        spin(0.7)
        rt.tick()
        rt.answer(rt.card, "done")
        check(h.todos.value[0].done, "and ticked from there")
        go(9, 0)
        rt.tick()
        spin(0.8)
        check(rt.card.count == 1 && rt.onScreen, "the reminder comes up")
        if let i = Islands.shared.active { shot(i.panel, "medicine-card") }
        spin(0.6)
        m.record(get("Alpha"), m.lines[0].slot, .taken)
        rt.tick()
        check(rt.card.isEmpty && !rt.onScreen, "and goes away when it’s ticked somewhere else")
        a = get("Alpha")
        a.left = 4
        m.save(a)
        spin(0.7)
        m.record(get("Alpha"), m.lines[0].slot, nil)
        m.record(get("Alpha"), m.lines[0].slot, .taken)
        let warned = wait(3) { Islands.shared.active?.island.toast?.detail?.hasPrefix("Runs out in") == true }
        spin(0.7)
        check(warned, "says that it runs out")
        if let i = Islands.shared.active { shot(i.panel, "medicine-low") }
        Islands.shared.all.forEach { $0.close(animated: false) }

        q.show("Call the bank tomorrow 4pm")
        spin(0.5)
        shot(q.panel!, "add-bar")
        let armed = Escape.needed
        Escape.press()
        check(armed && q.panel?.isVisible == false && q.text == "Call the bank tomorrow 4pm", "Esc closes it and keeps the text")
        q.show()
        spin(0.2)
        q.plain = true
        check(q.entry.title == "Call the bank tomorrow 4pm" && q.entry.day == nil, "the date can be turned down")
        q.plain = false
        h.todos.value = []
        check(
            q.key(36) && q.panel?.isVisible == false && wait(2) { h.todos.value.first?.text == "Call the bank" } && q.text.isEmpty,
            "Return adds it")
        spin(0.8)
        if let i = Islands.shared.active {
            shot(i.panel, "add-done")
            i.island.toast?.choices.first?.run()
            check(h.todos.value.isEmpty, "Undo takes it back")
        }
        q.show("tomorrow 4pm")
        _ = q.key(36)
        check(q.panel?.isVisible == true && q.note != nil, "asks what it’s about")
        q.text = ""
        q.hide()
        let f = CommandFinder()
        f.query = "call the bank tomorrow 4pm"
        check(f.results.first?.id == "task", "search offers it too")
        f.query = "safari"
        check(!f.results.contains { $0.id == "task" }, "but not for everything")

        // The page itself, with made-up medicines.
        let s0 = Medicines.shared
        let real = Date()
        func demo(_ n: String, _ d: String, _ t: [Int], _ left: Double?, _ f: (inout Medicine) -> Void = { _ in }) -> Medicine {
            var x = s0.new()
            x.name = n
            x.detail = d
            x.times = t
            x.left = left
            x.first = Usage.key(real.addingTimeInterval(-86400 * 40))
            x.settled = Usage.key(real.addingTimeInterval(-86400))
            f(&x)
            return x
        }
        s0.list.value = [
            demo("Vitamin D", "1000 IU", [540], 64), demo("Magnesium", "after dinner", [1230], 5),
            demo("Eye drops", "both eyes", [480, 840, 1200], nil) {
                $0.unit = .drop
                $0.each = 2
            },
            demo("Ibuprofen", "200 mg", [], 18) { $0.apart = 6 },
        ]
        for d in 1..<30 {
            let day = real.addingTimeInterval(-86400 * Double(d))
            for x in s0.list.value {
                for t in x.times where !(d % 11 == 0 && t == 840) {
                    s0.doses.value.append(
                        Dose(
                            medicine: x.id, day: Usage.key(day), slot: "\(t)", due: t, state: d % 7 == 0 && t > 800 ? .missed : .taken,
                            at: Calendar.current.date(bySettingHour: t / 60, minute: t % 60, second: 0, of: day)!, amount: x.each))
                }
            }
        }
        if let l = s0.lines.first { s0.record(l.medicine, l.slot, .taken) }
        if let i = Islands.shared.active {
            i.open(.medicine)
            i.island.pinned = true
            spin(1)
            shot(i.panel, "medicine-list")
            s0.draft = s0.new()
            spin(0.6)
            shot(i.panel, "medicine-new")
            Routine.shared.steps.value = [Step(start: 510, text: "Breakfast"), Step(start: 1170, text: "Dinner")]
            var both = s0.list.value[1]
            both.lines = [Routine.shared.steps.value[1].id]
            both.last = Usage.key(real.addingTimeInterval(86400 * 9))
            s0.draft = nil
            spin(0.1)
            s0.draft = both
            spin(0.6)
            shot(i.panel, "medicine-routine")
            s0.draft = nil
            spin(0.1)
            var needs = s0.list.value[3]
            needs.name = "Ibuprofen"
            s0.draft = needs
            spin(0.6)
            shot(i.panel, "medicine-needed")
            s0.draft = nil
            spin(0.1)
            var often = s0.list.value[2]
            often.days = [2, 4, 6]
            s0.draft = often
            spin(0.6)
            shot(i.panel, "medicine-often")
            s0.draft = nil
            Routine.shared.steps.value = []
            i.open(.todo)
            h.todos.value = [
                Todo(text: "Call the bank", due: real.addingTimeInterval(86400), timed: true),
                Todo(
                    text: "Water the plants", due: Calendar.current.startOfDay(for: real), timed: false, again: Again(unit: .day, every: 3)),
                Todo(text: "Book the studio"),
            ]
            spin(0.6)
            shot(i.panel, "add-todo")
            i.open(.tools)
            spin(0.6)
            shot(i.panel, "medicine-tools")
            i.close(animated: false)
        }
        func page<V: View>(_ v: V, _ n: String) {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 676, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = .black
            w.contentView = NSHostingView(rootView: v.foregroundStyle(.white).padding(12))
            w.orderFrontRegardless()
            spin(0.5)
            shot(w, n)
            w.close()
        }
        page(MedicineTab(history: true), "medicine-history")
        page(MedicineTab(history: true, span: 90), "medicine-history90")
        s0.list.value = []
        s0.doses.value = []
        page(MedicineTab(), "medicine-empty")
        Islands.shared.all.forEach { $0.close() }
        h.todos.value = []
    }
    if group == "links" {
        let fm = FileManager.default
        let dir = Files.dir.appendingPathComponent("work")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func picture(_ w: Int, _ h: Int, _ d: (CGContext) -> Void) -> CGImage {
            let c = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            d(c)
            return c.makeImage()!
        }
        func colour(_ i: CGImage, _ x: Int, _ y: Int) -> NSColor {
            NSBitmapImageRep(cgImage: i).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        }
        func size(_ u: URL) -> (Int, Int) {
            let i = try! FileActions.load(u, resize: nil).0
            return (i.width, i.height)
        }
        func soon<T>(_ s: TimeInterval = 12, _ f: @escaping () async -> T) -> T? {
            var r: T?
            Task { r = await f() }
            _ = wait(s) { r != nil }
            return r
        }

        let noisy = picture(1600, 900) { c in
            for i in 0..<9000 {
                c.setFillColor(
                    CGColor(
                        red: CGFloat(i * 37 % 255) / 255, green: CGFloat(i * 91 % 255) / 255, blue: CGFloat(i * 13 % 255) / 255, alpha: 1))
                c.fill(CGRect(x: i * 7919 % 1600, y: i * 104729 % 900, width: 40, height: 40))
            }
        }
        let photo = dir.appendingPathComponent("Beach.png")
        let pdf = dir.appendingPathComponent("Both.pdf")
        let tray = h.tray
        try! NSBitmapImageRep(cgImage: noisy).representation(using: .png, properties: [:])!.write(to: photo)
        _ = try! FileActions.pdf([.init(photo)], into: dir, name: "Both")
        print("tasks")
        let td = Todoist.parse(
            [
                "results": [
                    ["id": "b", "content": "Later", "priority": 4, "due": NSNull()],
                    ["id": "a", "content": "Call", "priority": 1, "due": ["date": "2026-12-22T10:00:00"]], ["content": "no id"],
                ], "next_cursor": NSNull(),
            ] as [String: Any])
        check(
            td?.map(\.id) == ["a", "b"] && td?[0].due == "2026-12-22" && Todoist.parse(["error": "x"]) == nil,
            "Todoist tasks, dated ones first")
        let md = "# Plan\r\n- [ ] One\r\n  - [ ] Two\r\n- [x] Done\r\n```\r\n- [ ] code\r\n```\r\n- [ ] One\r\n"
        let ob = Obsidian.open(in: md)
        check(ob.map(\.title) == ["One", "Two", "One"], "open checkboxes in a note")
        check(
            Obsidian.ticking(ob[2], in: md)
                == "# Plan\r\n- [ ] One\r\n  - [ ] Two\r\n- [x] Done\r\n```\r\n- [ ] code\r\n```\r\n- [x] One\r\n"
                && Obsidian.ticking(ob[1], in: "gone") == nil, "ticks that line only, or nothing")
        check(
            Obsidian.ticking(ob[1], in: "New first line\r\n" + md)?.contains("  - [x] Two\r\n") == true
                && Obsidian.adding("New", to: "Hi") == "Hi\n- [ ] New\n"
                && Obsidian.adding("New", to: "- [ ] A\nend") == "- [ ] A\n- [ ] New\nend",
            "still finds it after an edit, and adds after the last one")
        let note = dir.appendingPathComponent("Tasks.md")
        try! "- [ ] Send the invoice\n- [ ] Book the studio\n- [ ] Reply to Sam\n".write(to: note, atomically: true, encoding: .utf8)
        Obsidian.shared.use(note)
        Obsidian.shared.complete(Obsidian.shared.items[1])
        check(
            (try? String(contentsOf: note, encoding: .utf8)) == "- [ ] Send the invoice\n- [x] Book the studio\n- [ ] Reply to Sam\n"
                && Obsidian.shared.items.count == 2, "works on a real note")
        check(
            SmartHome.symbol("Living Room Lights Off") == "lightbulb.fill" && SmartHome.symbol("Good Night") == "moon.fill"
                && SmartHome.symbol("Resize Images") == nil && SmartHome.symbol("Backlog Report") == nil, "tells home shortcuts from others"
        )

        print("sales")
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        func charge(_ id: String, _ a: Int, _ c: String = "usd", back: Int = 0, ok: Bool = true) -> [String: Any] {
            [
                "id": id, "amount": a, "amount_refunded": back, "currency": c, "paid": ok, "status": ok ? "succeeded" : "failed",
                "created": 1_800_000_100, "description": NSNull(),
            ]
        }
        let st = Sales.parse(
            .stripe,
            [
                "data": [
                    charge("1", 1099), charge("2", 500, back: 500), charge("3", 900, ok: false), charge("4", 2000, back: 500),
                    charge("5", 700, "jpy"),
                ], "has_more": true,
            ], since: since)!
        check(
            st.sales.map(\.amount) == [1099, 1500, 700] && st.next == "5"
                && Sales.total(st.sales).map { $0.amount == 2599 && $0.currency == "USD" } == true, "Stripe: refunds and failures left out")
        check(
            Sales.value(700, "JPY") == 700 && Sales.value(700, "USD") == 7 && Sales.value(500, "ISK") == 5
                && Sales.money(1099, "USD").contains("10.99") && !Sales.money(700, "JPY").contains("."), "currencies without cents")
        let gu = Sales.parse(
            .gumroad,
            [
                "success": true, "next_page_key": "k",
                "sales": [
                    [
                        "id": "a", "price": 1000, "currency": "usd", "created_at": "2027-01-15T09:00:00Z", "product_name": "Icons",
                        "refunded": false,
                    ], ["id": "b", "price": 1000, "currency": "usd", "created_at": "2026-01-01T00:00:00Z", "product_name": "Old"],
                    ["id": "c", "price": 0, "created_at": "2027-01-15T09:00:00Z"],
                ],
            ] as [String: Any], since: since)!
        check(gu.sales.map(\.id) == ["a"] && gu.next == "k", "Gumroad: only today’s")
        func order(_ id: String, _ d: String, _ s: String = "paid") -> [String: Any] {
            [
                "id": id,
                "attributes": [
                    "total": 1199, "currency": "USD", "status": s, "refunded": false, "created_at": d,
                    "first_order_item": ["product_name": "License"],
                ] as [String: Any],
            ]
        }
        let le = Sales.parse(
            .lemon,
            [
                "meta": ["page": ["currentPage": 1, "lastPage": 3]],
                "data": [order("1", "2027-01-15T09:45:53.000000Z"), order("2", "2027-01-15T09:45:53.000000Z", "failed")],
            ], since: since)!
        let l2 = Sales.parse(
            .lemon, ["meta": ["page": ["currentPage": 1, "lastPage": 3]], "data": [order("9", "2020-01-15T09:45:53.000000Z")]], since: since
        )!
        check(
            le.sales.count == 1 && le.sales[0].title == "License" && le.next == "2" && l2.next == nil && l2.sales.isEmpty,
            "Lemon Squeezy: stops at yesterday")
        Sales.shared.connect(.stripe, "sk_live_x")
        check(Sales.shared.shops.isEmpty && Sales.shared.note != nil, "refuses a key that could move money")
        Islands.shared.rebuild()
        let isl = Islands.shared.active!
        Sales.shared.take([st.sales[0]])
        check(isl.island.mode == .closed, "quiet about earlier orders")
        Sales.shared.take(st.sales)
        check(isl.island.toast?.title == "2 new orders", "tells about new ones")
        Sales.shared.take(st.sales)
        isl.close(animated: false)
        spin(0.7)

        print("the same on every Mac")
        func T(_ id: String, _ t: String, _ e: Double? = nil) -> [String: Any] {
            var d: [String: Any] = ["id": id, "text": t]
            if let e { d["edited"] = e }
            return d
        }
        func texts(_ a: [Any]) -> [String] { a.map { ($0 as? [String: Any])?["text"] as? String ?? $0 as? String ?? "" } }
        check(Set(texts(Sync.merge(base: [], mine: [T("1", "a")], theirs: [T("2", "b")]))) == ["a", "b"], "first time: nothing is lost")
        let base = [T("1", "a"), T("2", "b"), T("3", "c")]
        check(
            texts(Sync.merge(base: base, mine: [T("1", "a"), T("3", "c")], theirs: [T("1", "A"), T("2", "b"), T("3", "c"), T("4", "d")]))
                == ["d", "A", "c"], "removals, edits and additions all arrive")
        check(
            texts(Sync.merge(base: base, mine: [T("1", "a!"), T("2", "b"), T("3", "c")], theirs: [T("2", "b"), T("3", "c")])).contains(
                "a!"), "an edit beats a removal")
        check(
            texts(Sync.merge(base: [T("1", "a", 1)], mine: [T("1", "mine", 5)], theirs: [T("1", "theirs", 9)])) == ["theirs"]
                && texts(Sync.merge(base: [], mine: ["#fff", "#000"], theirs: ["#000", "#111"])) == ["#111", "#fff", "#000"],
            "the newer edit wins")
        Sync.root = dir.appendingPathComponent("Cloud")
        try! fm.createDirectory(at: Sync.root, withIntermediateDirectories: true)
        Prefs.d.set(true, forKey: "syncItems")
        h.todos.value = [Todo(text: "Here")]
        _ = soon {
            await Sync.shared.run()
            return true
        }
        let file = Sync.root.appendingPathComponent("Perch/To-Do.json")
        var other = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [[String: Any]] ?? []
        check(other.count == 1, "written to the folder")
        other.append(["id": UUID().uuidString, "text": "From the other Mac", "done": false])
        try! JSONSerialization.data(withJSONObject: other).write(to: file)
        h.todos.value[0].done = true
        _ = soon {
            await Sync.shared.run()
            return true
        }
        check(
            h.todos.value.count == 2 && h.todos.value.contains { $0.text == "Here" && $0.done }
                && ((try? String(contentsOf: file, encoding: .utf8))?.contains("From the other Mac") == true), "both Macs’ changes are kept"
        )
        try! "{broken".write(to: file, atomically: true, encoding: .utf8)
        _ = soon {
            await Sync.shared.run()
            return true
        }
        check(
            (try? String(contentsOf: file, encoding: .utf8)) == "{broken" && h.todos.value.count == 2 && Sync.shared.note != nil,
            "a damaged file is left alone")
        Prefs.d.set(false, forKey: "syncItems")
        Prefs.d.set(true, forKey: "syncSettings")
        Prefs.d.set(true, forKey: "faceUnlock")
        check(
            Sync.shared.parts.first?.read().contains { (($0 as? [String: Any])?["id"] as? String).map(Sync.own.contains) ?? true } == false,
            "nothing private in synced settings")
        Prefs.d.set(false, forKey: "faceUnlock")
        Prefs.d.set(false, forKey: "syncSettings")

        print("clock, watermark and rewriting")
        let noon = ISO8601DateFormatter().date(from: "2026-12-22T20:00:00Z")!
        let utc = TimeZone(identifier: "UTC")!
        check(
            City(name: "Kolkata", zone: "Asia/Kolkata").gap(at: noon, from: utc) == "Tomorrow, 5 h 30 min ahead"
                && City(name: "LA", zone: "America/Los_Angeles").gap(at: noon, from: utc) == "Today, 8 h behind"
                && City(name: "X", zone: "UTC").gap(at: noon, from: utc) == "Same time", "how far away other cities are")
        check(
            Cities.find("tok").first?.zone == "Asia/Tokyo" && Cities.find("york").first?.name == "New York" && Cities.find("").isEmpty,
            "finds cities")
        for (n, z) in [
            ("Tokyo", "Asia/Tokyo"), ("London", "Europe/London"), ("New York", "America/New_York"), ("Sydney", "Australia/Sydney"),
        ] { Cities.shared.add(City(name: n, zone: z)) }
        check(
            soon(20) { await Cities.shared.look("Chennai") } == true && Cities.shared.list.value.last?.zone == "Asia/Kolkata",
            "looks up a city that isn’t listed")
        let wx = soon(20) { try? await Weather.load("Tokyo", fahrenheit: false) }
        check(
            (wx??.sun).map { $0.rise < $0.set && $0.offset == 32400 && !$0.riseText.isEmpty } == true,
            "sunrise and sunset: \((wx??.sun).map { $0.riseText + " to " + $0.setText } ?? "none")")
        let plain = picture(1000, 500) {
            $0.setFillColor(CGColor(gray: 0.5, alpha: 1))
            $0.fill(CGRect(x: 0, y: 0, width: 1000, height: 500))
        }
        let block = dir.appendingPathComponent("logo.png")
        try! NSBitmapImageRep(
            cgImage: picture(50, 50) {
                $0.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
                $0.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
            }
        ).representation(using: .png, properties: [:])!.write(to: block)
        func reds(_ i: CGImage) -> [(Int, Int)] {
            stride(from: 5, to: 1000, by: 10).flatMap { x in
                stride(from: 5, to: 500, by: 10).compactMap { y in
                    colour(i, x, y).redComponent > 0.7 && colour(i, x, y).greenComponent < 0.45 ? (x, y) : nil
                }
            }
        }
        let br = reds(Watermark(image: block.path, spot: .bottomRight, size: 10, opacity: 100).put(on: plain))
        let tl = reds(Watermark(image: block.path, spot: .topLeft, size: 10, opacity: 100, turn: 45).put(on: plain))
        check(
            !br.isEmpty && br.allSatisfy { $0.0 > 850 && $0.1 > 350 } && !tl.isEmpty && tl.allSatisfy { $0.0 < 200 && $0.1 < 200 },
            "a watermark sits in its corner, also when turned")
        check(
            Watermark().put(on: plain) === plain
                && Reader.text(in: Watermark(text: "Studio Sample", spot: .center, size: 20, opacity: 90).put(on: plain)).contains("Studio"),
            "words can be read")
        let marked = Watermark(text: "Studio Sample", spot: .center, size: 20, opacity: 30, turn: -30).put(on: noisy)
        try! NSBitmapImageRep(cgImage: marked).representation(using: .png, properties: [:])!.write(
            to: out.appendingPathComponent("rest-watermark.png"))
        check(Rewrite.tidy("<text> Hi </text>") == "Hi", "tidies the answer")
        if Rewrite.available {
            let r = soon(60) { try? await Rewrite.fix.run("i has two apple and she dont like it") }
            print("  \((r ?? nil) ?? "no answer")")
            check(((r ?? nil) ?? "").contains("I have two apples"), "corrects mistakes on this Mac")
        } else {
            print("  rewriting isn’t available on this Mac now")
        }
        TextActions.shared.show("i has two apple", at: NSPoint(x: 700, y: 600))
        spin(0.8)
        shot(TextActions.shared.panel!, "rest-text")
        TextActions.shared.result = "I have two apples."
        spin(0.5)
        shot(TextActions.shared.panel!, "rest-text-done")
        TextActions.shared.close()

        print("how it looks")
        for k in [Widgets.Kind.world, .sun] { Widgets.shared.spots.value[k.rawValue] = .init(x: 300, y: 300) }
        Prefs.d.set("Tokyo", forKey: "city")
        h.weather.refresh()
        _ = wait(15) { h.weather.now?.sun != nil }
        Widgets.shared.update()
        spin(0.8)
        for (n, w) in NSApp.windows.filter({ ($0.contentView as? FirstMouseHosting<WidgetView>) != nil }).enumerated() {
            shot(w, "rest-widget-\(n)")
        }
        Widgets.shared.spots.value = [:]
        Widgets.shared.update()
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
        func with(_ p: [String: Any], _ f: (IslandController) -> Void) {
            p.forEach {
                Prefs.d.set($1, forKey: $0)
                UserDefaults.standard.set($1, forKey: $0)
            }
            let i = IslandController(screen)
            i.island.pinned = true
            f(i)
            i.close()
            p.forEach {
                Prefs.d.removeObject(forKey: $0.key)
                UserDefaults.standard.removeObject(forKey: $0.key)
            }
        }
        with([
            "glass": true, "accent": "Blue", "panelWidth": 780.0, "panelHeight": 360.0, "rounded": true, "tab0": "world", "tab1": "sales",
            "tab2": "", "header-lock": false,
        ]) { i in
            check(Tab.header == [.home, .world, .sales, .clipboard, .quick, .tools], "tabs of your own")
            i.open(.world)
            spin(0.9)
            check(
                i.panel.frame.height == max(i.island.notch.height, 32) + 360 && i.panel.frame.width == 780 + i.island.ear * 2,
                "a larger panel")
            shot(i.panel, "rest-look")
        }
        with(["mono": true]) { i in
            i.open(.quick)
            spin(0.8)
            shot(i.panel, "rest-mono")
        }
        with(["beside": "clock"]) { i in
            spin(0.6)
            check(i.panel.frame.width == i.island.notch.width + 124 + i.island.ear * 2, "a clock beside the notch")
            shot(i.panel, "rest-clock")
        }
        check(Tab.header.count == 7 && Look.accent == Look.accents[0].color, "back to the usual look")
        tray.add([photo, pdf, block])
        with([:]) { i in
            i.open(.files)
            spin(1.5)
            shot(i.panel, "rest-files")
            Prefs.d.set("obsidian", forKey: "taskSource")
            UserDefaults.standard.set("obsidian", forKey: "taskSource")
            i.open(.reminders)
            spin(0.7)
            shot(i.panel, "rest-obsidian")
            UserDefaults.standard.removeObject(forKey: "taskSource")
        }
        Obsidian.shared.use(nil)
        check(DragAll.Handle(frame: .zero).intrinsicContentSize.width > 50, "a handle to drag everything")
    }
    if group == "last" {
        func soon<T>(_ s: TimeInterval = 12, _ f: @escaping () async -> T) -> T? {
            var r: T?
            Task { r = await f() }
            _ = wait(s) { r != nil }
            return r
        }
        print("displays")
        check(
            Monitors.packet([0x10]) == [0x82, 1, 0x10, 0xFD] && Monitors.packet([0x10, 0, 50]).reduce(0x6E ^ 0x51, ^) == 0,
            "asks and tells in the display's own format")
        let r: [UInt8] = [0x6e, 0x88, 2, 0, 0x10, 0, 0, 0x64, 0, 0x32, 0xF2]
        check(Monitors.reply(r).map { $0.now == 50 && $0.top == 100 } == true, "reads an answer")
        var bad = r
        bad[9] = 1
        check(Monitors.reply(bad) == nil && Monitors.reply([]) == nil, "a garbled answer is ignored")
        var done = false
        Monitors.shared.update { done = true }
        _ = wait(8) { done }
        let ext = Tone.displays().filter { !$0.builtIn }
        print("  \(Monitors.shared.level.count) of \(ext.count) other displays answer")
        check(done && Monitors.shared.level.values.allSatisfy { (0...1).contains($0) }, "asks the displays that are connected")

        print("issues")
        let ln = Issues.linear(
            [
                "data": [
                    "viewer": [
                        "assignedIssues": [
                            "nodes": [
                                ["id": "a", "identifier": "ENG-12", "title": "Fix login", "url": "https://linear.app/x/issue/ENG-12/fix"],
                                ["id": "b", "title": "Bad", "url": "https://evil.example/x"],
                            ]
                        ]
                    ]
                ]
            ] as [String: Any])
        check(ln?.map(\.place) == ["ENG-12"] && Issues.linear(["errors": []] as [String: Any]) == nil, "Linear")
        let pl = Issues.plane(
            ["data": [["id": "a", "name": "Ship it", "identifier": "WEB-4"], ["id": "b", "name": "Bad", "identifier": "../x"]]]
                as [String: Any], space: "team")
        check(pl?.map(\.url.absoluteString) == ["https://app.plane.so/team/browse/WEB-4/"], "Plane")
        check(
            Tracker.plane("https://app.plane.so/my-team plane_api_1").map { $0.space == "my-team" && $0.key == "plane_api_1" } == true
                && Tracker.plane("plane_api_1") == nil && Tracker.plane("a/../b? k") == nil && !Tracker.linear.accepts("two words"),
            "keys are checked before they are kept")
        for t in Tracker.allCases {
            let c = soon(25) { await Issues.load(t, t == .plane ? "perch-test not-a-key" : "not-a-key").code }
            check(c == 401 || c == 400, "\(t.label) answers and refuses a made-up key: \(c ?? 0)")
        }

        print("listening")
        let l = Listening.shared
        let d0 = Date().addingTimeInterval(-600)
        func song(_ t: String, _ a: String, _ p: Bool = true) -> Media.Track {
            Media.Track(title: t, artist: a, duration: 200, playing: p, app: "Music")
        }
        l.hear(song("One", "Ann"), at: d0)
        l.hear(song("One", "Ann", false), at: d0 + 20)
        l.hear(song("One", "Ann"), at: d0 + 100)
        l.hear(song("Two", "Ann"), at: d0 + 120)
        l.hear(song("Three", "Bo"), at: d0 + 130)
        l.hear(nil, at: d0 + 200)
        check(
            l.plays.value.map(\.title) == ["Three", "One"] && l.plays.value.map(\.seconds) == [70, 40],
            "counts time heard, without pauses, and skips short plays: \(l.plays.value.map { "\($0.title) \($0.seconds)" })")
        l.plays.value += (0..<9).map {
            Play(
                title: ["Evening Light", "Harbor", "Slow Train"][$0 % 3], artist: $0 % 3 == 1 ? "The Quays" : "Mira Vale", app: "Music",
                at: Date().addingTimeInterval(Double(-$0) * 7000 - 900), seconds: 240)
        }
        let rc = Recap(l.plays.value, since: Date().addingTimeInterval(-86400 * 7))
        check(
            rc.artist == "Mira Vale" && rc.minutes == 37 && rc.songs.first?.count == 3 && Recap(l.plays.value, since: Date()).plays == 0,
            "sums up a week: \(rc.minutes) \(rc.artist ?? "")")
        if let i = RecapCard.picture(rc, 7) {
            try! NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(
                to: out.appendingPathComponent("last-recap.png"))
        } else {
            check(false, "makes a picture")
        }

        print("lyrics and songs")
        check((soon(20) { await Lyrics.fetch("Yesterday", "The Beatles") }?.count ?? 0) > 5, "finds timed lyrics")
        check(
            SongFinder.parse("Harbor\nThe Quays\nHarbor").map { $0.title == "Harbor" && $0.artist == "The Quays" } == true
                && SongFinder.parse("\n\n") == nil && SongFinder.parse("\n\nHarbor")?.artist == "", "reads the answer")
        let rec = SongFinder.recipe().flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        check((rec?["WFWorkflowActions"] as? [Any])?.count == 3, "makes the shortcut")
        LyricsBar.show(true)
        spin(0.4)
        check(LyricsBar.window?.isVisible == true && LyricsBar.window?.ignoresMouseEvents == true, "desktop lyrics never take clicks")
        LyricsBar.show(false)
        check(LyricsBar.window?.isVisible == false, "and go away")

        print("shelves and links")
        let dir = Files.dir.appendingPathComponent("s")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = (0..<14).map { i -> URL in
            let u = dir.appendingPathComponent("File \(i).txt").standardizedFileURL
            try! "\(i)".write(to: u, atomically: true, encoding: .utf8)
            return u
        }
        let s = Shelves.shared
        let tray = h.tray
        tray.add([f[0], f[1]])
        s.remember(tray.files, stays: true)
        tray.clear()
        check(s.list.count == 1 && s.list[0].stays && s.list[0].label == "File 0.txt and 1 more", "a kept shelf stays kept when cleared")
        for i in 2..<14 {
            tray.add([f[i]])
            tray.clear()
        }
        check(s.list.filter(\.stays).count == 1 && s.list.filter { !$0.stays }.count == 10, "ten recent ones, and the kept one")
        tray.add([f[5]])
        try! FileManager.default.moveItem(at: f[1], to: dir.appendingPathComponent("Moved.txt"))
        tray.open(s.list[0])
        check(tray.files.map(\.lastPathComponent) == ["File 0.txt", "Moved.txt"], "opens again, even after a file moved")
        s.forgetRecent()
        s.remove(s.list[0])
        check(s.list.isEmpty && FileManager.default.fileExists(atPath: f[0].path), "removing a shelf leaves the files")
        check(
            LauncherTab.web("example.com/a")?.absoluteString == "https://example.com/a" && LauncherTab.web("file:///etc/passwd") == nil
                && LauncherTab.web("javascript:alert(1)") == nil && LauncherTab.web("hello") == nil, "only web links")

        print("Esc")
        do {
            Prefs.d.set(true, forKey: "openOnHover")
            let s = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
            let i = IslandController(s)
            let notch = NSPoint(x: i.frame(for: .closed).midX, y: i.frame(for: .closed).midY)
            IslandController.pointer = { notch }
            i.open(.home)
            spin(0.2)
            i.close(animated: true)
            i.entered()
            spin(0.8)
            let shut = i.island.mode == .closed
            IslandController.pointer = { NSPoint(x: notch.x, y: notch.y - 600) }
            spin(0.3)
            IslandController.pointer = { notch }
            i.entered()
            check(shut && wait(2) { i.island.mode == .open }, "stays closed with the pointer on the notch, and opens when it comes back")
            i.close()
            IslandController.pointer = { NSEvent.mouseLocation }
            Prefs.d.removeObject(forKey: "openOnHover")
            spin(0.1)
        }
        do {
            spin(0.2)
            let quiet = !Escape.armed && !Escape.press()
            Spotlight.shared.toggle()
            spin(0.2)
            let a = Escape.armed
            Escape.press()
            check(quiet && a && !Spotlight.shared.on, "turns the spotlight off")
            Magnifier.shared.make()
            Escape.refresh()
            spin(0.2)
            let b = Escape.armed
            Escape.press()
            check(b && !Magnifier.shared.on, "turns the magnifier off")
            Shelf.shared.show(at: NSPoint(x: 300, y: 300))
            Palette.shared.show()
            spin(0.2)
            Escape.press()
            let one = Palette.shared.panel?.isVisible == false && Shelf.shared.visible
            Escape.press()
            check(one && !Shelf.shared.visible, "closes one thing at a time")
            TextActions.shared.show("Hello", at: NSPoint(x: 400, y: 400))
            spin(0.2)
            let c = Escape.armed
            Escape.press()
            check(c && TextActions.shared.panel?.isVisible == false, "closes the text actions")
            Wheel.shared.toggle()
            spin(0.2)
            let w = Wheel.shared.on
            Escape.press()
            check(w && !Wheel.shared.on, "closes the app wheel")
            spin(0.3)
            check(!Escape.armed && !Escape.needed, "belongs to other apps again when nothing is open")
        }

        print("the helper and trying things")
        check(
            !Lid.shared.on && Fans.removeScript.contains("disablesleep 0")
                && soon { await Shell.run("/bin/sh", ["-n"], input: Fans.removeScript).code } == 0,
            "removing the helper lets the Mac sleep again")
        LiveCheck.shared.feel("knock")
        spin(1)
        LiveCheck.shared.got("knock", "Heard 2 knocks")
        LiveCheck.shared.stopFeeling()
        check(LiveCheck.shared.trying == nil && LiveCheck.shared.felt["knock"] == "Heard 2 knocks", "waits for a knock and stops")
        LiveCheck.shared.feel("edge")
        let vol = h.sound.volume
        Edges.shared.touch(0, 0, 0)
        for i in 0...20 { Edges.shared.touch(1, 0.99, 0.2 + Float(i) * 0.02) }
        check(LiveCheck.shared.felt["edge"]?.contains("up the right") == true && h.sound.volume == vol, "trying a slide changes nothing")
        LiveCheck.shared.stopFeeling()
        check(Edges.shared.trial == nil, "and is over afterwards")

        print("how it looks")
        for k in ["listening"] {
            Prefs.d.set(true, forKey: k)
            UserDefaults.standard.set(true, forKey: k)
        }
        h.launcher.value = LauncherTab.fromDock().prefix(4) + ["https://www.example.com"]
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
        let i = IslandController(screen)
        i.island.pinned = true
        h.battery.start()
        tray.clear()
        tray.add([f[2], f[3]])
        for t in [Tab.listening, .issues, .power, .displays, .files, .launcher] {
            i.open(t)
            spin(0.8)
            shot(i.panel, "last-\(t.rawValue)")
        }
        i.close()
        UserDefaults.standard.removeObject(forKey: "listening")
        check(true, "new pages")
    }
    for n in ["licenses", "x", "face", "unlock", "github", "linear", "plane", "todoist", "sales-stripe", "sales-gumroad", "sales-lemon"] {
        Vault.remove(n)
    }
    print(failures == 0 ? "all passed" : "\(failures) failed")
    exit(failures == 0 ? 0 : 1)
}

let suite = "perch-tests-\(getpid())"
MainActor.assumeIsolated {
    Vault.prefix = suite + "."
    Prefs.d = UserDefaults(suiteName: suite)!
    Hub.pasteboard = NSPasteboard(name: .init(suite))
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
}
RunLoop.main.perform { MainActor.assumeIsolated { run() } }
RunLoop.main.run()
