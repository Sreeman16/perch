import ScreenCaptureKit
import SwiftUI

/// Joins pictures taken while a page scrolls into one tall picture.
struct Stitcher {
    private(set) var pieces: [CGImage] = []  // top to bottom
    private(set) var height = 0
    private var last: [[Int]] = []
    static let limit = 40_000

    /// Each row as the brightness of 48 slices, which is enough to recognise it again.
    static func rows(_ i: CGImage) -> [[Int]] {
        let w = 48 * 4
        let h = i.height
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { b in
            let c = CGContext(
                data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            c?.interpolationQuality = .medium
            c?.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (0..<h).map { y in
            (0..<48).map { x in
                let o = y * w + x * 4
                return Int(px[o]) + Int(px[o + 1]) + Int(px[o + 2]) + Int(px[o + 3])
            }
        }
    }
    private static func gap(_ a: [Int], _ b: [Int]) -> Int {
        var s = 0
        for i in 0..<48 { s += abs(a[i] - b[i]) }
        return s
    }

    /// How far `b` has scrolled down from `a`, and how many rows at the bottom stayed in place. Nil when nothing lines up.
    static func shift(_ a: [[Int]], _ b: [[Int]]) -> (by: Int, foot: Int)? {
        let h = a.count
        let same = 48 * 6
        guard h == b.count, h > 40 else { return nil }
        var top = 0
        while top < h, gap(a[top], b[top]) < same { top += 1 }
        if top == h { return (0, 0) }
        var foot = 0
        while foot < h - top, gap(a[h - 1 - foot], b[h - 1 - foot]) < same { foot += 1 }
        let n = h - top - foot
        guard n > 40 else { return (0, 0) }  // a blinking cursor or a small animation
        var best = (cost: Double.infinity, by: 0)
        for d in 1..<(n - max(24, n / 8)) {
            var s = 0
            var k = 0
            for y in stride(from: 0, to: n - d, by: 3) {
                s += gap(a[top + d + y], b[top + y])
                k += 1
                if k == 24, Double(s) / 24 > max(best.cost * 3, 1500) { break }
            }
            let c = Double(s) / Double(k)
            if c < best.cost { best = (c, d) }
        }
        return best.cost < Double(48 * 14) ? (best.by, foot) : nil
    }

    enum Result { case first, still, added, lost, full }
    mutating func add(_ i: CGImage) -> Result {
        let r = Self.rows(i)
        guard !last.isEmpty else {
            pieces = [i]
            height = i.height
            last = r
            return .first
        }
        guard let s = Self.shift(last, r) else { return .lost }
        guard s.by > 0 else { return .still }
        guard height + s.by <= Self.limit else { return .full }
        // Take the footer off, add what scrolled into view, and put the footer back.
        var cut = s.foot
        while cut > 0, let p = pieces.last {
            if p.height <= cut {
                cut -= p.height
                height -= p.height
                pieces.removeLast()
            } else {
                pieces[pieces.count - 1] = p.cropping(to: CGRect(x: 0, y: 0, width: p.width, height: p.height - cut))!
                height -= cut
                cut = 0
            }
        }
        let n = s.by + s.foot
        pieces.append(i.cropping(to: CGRect(x: 0, y: i.height - n, width: i.width, height: n))!)
        height += n
        last = r
        return .added
    }
    func picture() -> CGImage? {
        guard let f = pieces.first,
            let c = CGContext(
                data: nil, width: f.width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: f.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        var y = height
        for p in pieces {
            y -= p.height
            c.draw(p, in: CGRect(x: 0, y: y, width: p.width, height: p.height))
        }
        return c.makeImage()
    }
}

/// Choose an area, scroll it yourself, and get one tall picture.
@MainActor
final class LongShot {
    static let shared = LongShot()
    private var pickers: [NSWindow] = []
    private var running = false
    private var stopNow = false

    func start() {
        guard !running, pickers.isEmpty else { return }
        guard Access.screen else {
            Islands.shared.show(
                Toast(
                    symbol: "hand.raised.fill", title: "Allow Screen Recording", detail: "Then reopen \(appName) and try again",
                    color: .orange), for: 6)
            return Access.askScreen()
        }
        Islands.shared.all.forEach { $0.close(animated: true) }
        for s in NSScreen.screens {
            let w = PickWindow(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.level = .screenSaver
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentView = PickView { [weak self] r in self?.picked(r.map { w.convertToScreen($0) }, s) }
            w.orderFrontRegardless()
            pickers.append(w)
        }
        pickers.first?.makeKey()
        NSCursor.crosshair.set()
        Escape.refresh()
    }
    var active: Bool { running || !pickers.isEmpty }
    /// Before it starts, nothing is kept. While it runs, what is there so far is kept, like Done.
    func cancel() { if running { stopNow = true } else { picked(nil, NSScreen.screens[0]) } }
    private func picked(_ r: NSRect?, _ s: NSScreen) {
        pickers.forEach { $0.orderOut(nil) }
        pickers = []
        NSCursor.arrow.set()
        defer { Escape.refresh() }
        guard let r, r.width > 60, r.height > 60 else { return }
        running = true
        stopNow = false
        Task { @MainActor in
            await run(r, s)
            running = false
            Escape.refresh()
        }
    }
    private func run(_ r: NSRect, _ s: NSScreen) async {
        let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
            let d = c.displays.first(where: { $0.displayID == id })
        else { return NSSound.beep() }
        let filter = SCContentFilter(
            display: d, excludingApplications: c.applications.filter { $0.processID == getpid() }, exceptingWindows: [])
        let g = SCStreamConfiguration()
        g.sourceRect = CGRect(x: r.minX - s.frame.minX, y: s.frame.maxY - r.maxY, width: r.width, height: r.height).integral
        g.width = Int(g.sourceRect.width * s.backingScaleFactor)
        g.height = Int(g.sourceRect.height * s.backingScaleFactor)
        g.showsCursor = false
        let done = Choice(title: "Done") { [weak self] in self?.stopNow = true }
        var stitch = Stitcher()
        var quiet = Date()
        var begun = false
        let start = Date()
        while !stopNow, Date().timeIntervalSince(start) < 120, Date().timeIntervalSince(quiet) < (begun ? 5 : 20) {
            guard let i = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: g) else { break }
            var copy = stitch
            let (next, result) = await Task.detached { () -> (Stitcher, Stitcher.Result) in
                let r = copy.add(i)
                return (copy, r)
            }.value
            stitch = next
            if case .added = result {
                quiet = Date()
                begun = true
            }
            if case .full = result { break }
            var lost = false
            if case .lost = result { lost = true }
            var t = Toast(
                symbol: "arrow.up.and.down.text.horizontal", title: lost ? "Scroll back up a little" : "Scroll down slowly",
                detail: "\(stitch.height) pixels tall", color: lost ? .orange : .white)
            t.choices = [done]
            Islands.shared.show(t, for: 3)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        Islands.shared.all.forEach { $0.hideToast() }
        guard let p = stitch.picture() else { return NSSound.beep() }
        Capture.shared.keep(p)
    }
}

private final class PickWindow: NSPanel { override var canBecomeKey: Bool { true } }

private final class PickView: NSView {
    let done: (NSRect?) -> Void
    private var from: NSPoint?, area = NSRect.zero
    init(_ d: @escaping (NSRect?) -> Void) {
        done = d
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with e: NSEvent) { from = convert(e.locationInWindow, from: nil) }
    override func mouseDragged(with e: NSEvent) {
        guard let f = from else { return }
        let p = convert(e.locationInWindow, from: nil)
        area = NSRect(x: min(f.x, p.x), y: min(f.y, p.y), width: abs(f.x - p.x), height: abs(f.y - p.y))
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) { done(area) }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { done(nil) } }
    override func draw(_ r: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if area.width > 0 {
            NSColor.clear.setFill()
            area.fill(using: .copy)
            NSColor.white.setStroke()
            let p = NSBezierPath(rect: area.insetBy(dx: -1, dy: -1))
            p.lineWidth = 2
            p.stroke()
        } else {
            let t = "Drag over the part that scrolls. Esc cancels." as NSString
            let a: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.white,
            ]
            let z = t.size(withAttributes: a)
            t.draw(at: NSPoint(x: bounds.midX - z.width / 2, y: bounds.midY), withAttributes: a)
        }
    }
}
