import SwiftUI

/// Recognises quick back-and-forth movement, in any direction.
struct ShakeDetector {
    private struct Axis {
        var direction = 0
        var extreme: CGFloat?
        var turns: [TimeInterval] = []

        mutating func add(_ v: CGFloat, at t: TimeInterval, leg: CGFloat) {
            guard let e = extreme else {
                extreme = v
                return
            }
            if direction == 0 {
                if abs(v - e) > leg {
                    direction = v > e ? 1 : -1
                    extreme = v
                }
            } else if direction > 0 {
                if v > e {
                    extreme = v
                } else if e - v > leg {
                    direction = -1
                    extreme = v
                    turns.append(t)
                }
            } else {
                if v < e {
                    extreme = v
                } else if v - e > leg {
                    direction = 1
                    extreme = v
                    turns.append(t)
                }
            }
        }
    }

    let leg: CGFloat  // shortest stroke that counts, in points
    let turnsNeeded: Int
    let window: TimeInterval = 0.8
    private var x = Axis(), y = Axis()

    /// 0 needs a firm shake, 1 is normal, 2 reacts to a light one.
    init(level: Int) {
        leg = [48, 28, 16][min(max(level, 0), 2)]
        turnsNeeded = level <= 0 ? 4 : 3
    }

    mutating func add(_ p: CGPoint, at t: TimeInterval) -> Bool {
        x.add(p.x, at: t, leg: leg)
        y.add(p.y, at: t, leg: leg)
        x.turns.removeAll { t - $0 > window }
        y.turns.removeAll { t - $0 > window }
        guard max(x.turns.count, y.turns.count) >= turnsNeeded else { return false }
        x = Axis()
        y = Axis()
        return true
    }
}

/// Notices a drag in any app from the pointer alone, so it needs no permission and rests while the button is up.
@MainActor
final class Shelf: ObservableObject {
    static let shared = Shelf()
    private var monitor: Any?, timer: Timer?, baseline = 0, dragging = false, ticks = 0, shaken = false, detector = ShakeDetector(level: 1)
    private var elsewhere = false
    private var panel: IslandPanel?
    @Published var dropping = false
    var visible: Bool { panel?.isVisible == true }

    /// Holdall opens a shelf on the same shake. While it is open and set to do so, one shake opens only its shelf.
    static let holdall = "local.holdall.app"
    static var holdallShakes: Bool {
        leaves(
            to: !NSRunningApplication.runningApplications(withBundleIdentifier: holdall).isEmpty,
            shake: UserDefaults(suiteName: holdall)?.object(forKey: "shake"))
    }
    /// Holdall saves the setting only once it is changed, and it starts switched on.
    static func leaves(to running: Bool, shake: Any?) -> Bool { running && (shake as? Bool ?? true) }

    func update() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        timer?.invalidate()
        timer = nil
        guard Prefs.shake else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in MainActor.assumeIsolated { Shelf.shared.down() } }
    }
    private func down() {
        timer?.invalidate()
        baseline = NSPasteboard(name: .drag).changeCount
        dragging = false
        ticks = 0
        let t = Timer(timeInterval: 1 / 60, repeats: true) { _ in MainActor.assumeIsolated { Shelf.shared.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func tick() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            timer?.invalidate()
            timer = nil
            if dragging, shaken {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if Hub.shared.tray.files.isEmpty { Shelf.shared.close() } }
            }
            dragging = false
            shaken = false
            return
        }
        ticks += 1
        if !dragging {
            let p = NSPasteboard(name: .drag)
            guard ticks % 4 == 0, p.changeCount != baseline, Intake.canRead(p) else { return }
            dragging = true
            elsewhere = Self.holdallShakes
            detector = ShakeDetector(level: 1)
        }
        if !elsewhere, detector.add(NSEvent.mouseLocation, at: ProcessInfo.processInfo.systemUptime) {
            shaken = true
            show(at: NSEvent.mouseLocation)
        }
    }
    func show(at p: NSPoint) {
        let size = NSSize(width: 330, height: 212)
        let s = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.screens[0]).visibleFrame
        let w =
            panel
            ?? {
                let w = IslandPanel(
                    contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                    defer: false)
                w.isOpaque = false
                w.backgroundColor = .clear
                w.hasShadow = true
                w.level = .statusBar
                w.isReleasedWhenClosed = false
                w.hidesOnDeactivate = false
                w.isMovableByWindowBackground = true
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                w.appearance = NSAppearance(named: .darkAqua)
                let h = IslandHost(frame: NSRect(origin: .zero, size: size))
                let v = FirstMouseHosting(rootView: ShelfView())
                v.frame = h.bounds
                v.autoresizingMask = [.width, .height]
                h.addSubview(v)
                h.onDrag = { on in Shelf.shared.dropping = on }
                h.onDrop = { Hub.shared.tray.add($0) }
                w.onCancel = { Shelf.shared.close() }
                w.contentView = h
                return w
            }()
        panel = w
        // Beside the pointer, never under it.
        var o = NSPoint(x: p.x + 40, y: p.y - size.height / 2)
        if o.x + size.width > s.maxX - 8 { o.x = p.x - 40 - size.width }
        o.x = max(s.minX + 8, o.x)
        o.y = min(max(o.y, s.minY + 8), s.maxY - size.height - 8)
        w.setFrame(NSRect(origin: o, size: size), display: true)
        w.orderFrontRegardless()
    }
    func close() { panel?.orderOut(nil) }
    var window: NSWindow? { panel }
}

struct ShelfView: View {
    @ObservedObject private var tray = Hub.shared.tray
    @ObservedObject private var shelf = Shelf.shared
    @ObservedObject private var jobs = FileJobs.shared
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(jobs.busy ?? (tray.files.isEmpty ? "Files" : "\(tray.files.count) \(tray.files.count == 1 ? "file" : "files")")).font(
                    .system(size: 13, weight: .semibold))
                Spacer()
                if !tray.files.isEmpty { Round("trash", "Remove all from here", side: 26) { tray.clear() } }
                Round("xmark", "Close", side: 26) { shelf.close() }
            }
            .padding(.horizontal, 14).frame(height: 44)
            if tray.files.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 26, weight: .medium)).foregroundStyle(
                        shelf.dropping ? Look.accent : Look.dim)
                    Text(shelf.dropping ? "Let go to add" : "Drop it here").font(.system(size: 13, weight: .semibold))
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 24)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(tray.files, id: \.self) { FileCell(url: $0) } }.padding(.horizontal, 10)
                }.frame(maxHeight: .infinity)
                HStack(spacing: 8) {
                    DragAll(files: tray.files).fixedSize()
                    Spacer()
                    Pill("AirDrop") { jobs.airDrop(tray.files) }
                    MoreMenu(files: tray.files)
                }.padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
        .foregroundStyle(.white).background(
            RoundedRectangle(cornerRadius: 24, style: .continuous).fill(shelf.dropping ? Look.card : .black)
        ).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// Drags every file out together.
struct DragAll: NSViewRepresentable {
    let files: [URL]
    final class Handle: NSView, NSDraggingSource {
        var files: [URL] = []
        private let label = NSTextField(labelWithString: "Drag All")
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 14
            layer?.backgroundColor = NSColor(Look.raised).cgColor
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .white
            label.sizeToFit()
            addSubview(label)
            toolTip = "Drag every file out together"
            setAccessibilityLabel("Drag all files")
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: label.frame.width + 24, height: 28) }
        override func layout() {
            super.layout()
            label.setFrameOrigin(NSPoint(x: (bounds.width - label.frame.width) / 2, y: (bounds.height - label.frame.height) / 2))
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with e: NSEvent) {}
        override func mouseDragged(with e: NSEvent) {
            guard !files.isEmpty else { return }
            let items = files.enumerated().map { i, u in
                let d = NSDraggingItem(pasteboardWriter: u as NSURL)
                let k = CGFloat(min(i, 6)) * 5
                d.setDraggingFrame(
                    NSRect(x: bounds.midX - 24 + k, y: bounds.midY - 24 - k, width: 48, height: 48),
                    contents: NSWorkspace.shared.icon(forFile: u.path))
                return d
            }
            beginDraggingSession(with: items, event: e, source: self)
        }
        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
            c == .outsideApplication ? [.copy, .link, .generic] : []
        }
    }
    func makeNSView(context: Context) -> Handle { Handle(frame: .zero) }
    func updateNSView(_ v: Handle, context: Context) { v.files = files }
}
