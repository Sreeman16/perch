import Combine
import SwiftUI

/// A short message that drops out of the notch by itself.
struct Toast: Equatable {
    var symbol: String, title: String
    var detail: String?
    var level: Double?
    var color: Color = .white
    var tab: Tab?
    var link: URL?
    var choices: [Choice] = []
    var tap: Choice?
    /// Text that has to be shown in full, and who put it there.
    var long: String?
    var owner: ObjectIdentifier?
    /// Things from the daily routine.
    var due: [Due] = []
}

/// The notch on one display.
@MainActor
final class Island: ObservableObject {
    enum Mode: Equatable { case closed, peek, toast, open, snap }
    @Published var zone: Snap?
    static let zoneWidth: CGFloat = 64
    @Published var mode = Mode.closed
    @Published var tab = Tab.home
    @Published var toast: Toast?
    @Published var pinned = false
    @Published var dropping = false
    @Published var notice: String?

    /// Runs what was pressed and puts the message away.
    var onAnswer: () -> Void = {}
    func answer(_ c: Choice) {
        onAnswer()
        c.run()
    }

    let hasNotch: Bool
    let notch: NSSize
    init(hasNotch: Bool, notch: NSSize) {
        self.hasNotch = hasNotch
        self.notch = notch
    }

    /// Room for the small round corners where the black meets the top of the screen.
    var ear: CGFloat { hasNotch ? 8 : 0 }
    /// Space beside the notch while something is going on.
    func wing(music: Bool, timer: Bool) -> CGFloat { music && Prefs.songTitle ? 140 : timer ? 62 : music ? 38 : Beside.showing ? 62 : 0 }

    func size(_ m: Mode, wing: CGFloat) -> NSSize {
        switch m {
        case .closed: return NSSize(width: notch.width + wing * 2 + ear * 2, height: notch.height)
        case .peek: return NSSize(width: max(notch.width + 160, 340) + ear * 2, height: notch.height + 58)
        case .toast where toast?.long != nil:
            return NSSize(width: max(notch.width + 150, 470) + ear * 2, height: notch.height + LongToast.height(toast!.long!))
        case .toast where !(toast?.due.isEmpty ?? true):
            return NSSize(width: max(notch.width + 150, 430) + ear * 2, height: notch.height + RemindCard.height(toast!.due))
        case .toast where !(toast?.choices.isEmpty ?? true):
            return NSSize(width: max(notch.width + 230, 430) + ear * 2, height: notch.height + 56)
        case .toast: return NSSize(width: max(notch.width + 150, 330) + ear * 2, height: notch.height + (toast?.level != nil ? 34 : 56))
        case .snap: return NSSize(width: Self.zoneWidth * CGFloat(Snap.zones.count) + 24 + ear * 2, height: notch.height + 78)
        case .open: return NSSize(width: Prefs.panelWidth + ear * 2, height: max(notch.height, 32) + Prefs.panelHeight)
        }
    }
}

final class IslandPanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    // Esc is only taken while something is on screen.
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        Escape.refresh()
    }
    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        Escape.refresh()
    }
    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        Escape.refresh()
    }
    override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r }
}

/// Holds the SwiftUI content, reports the pointer, and takes dropped files.
final class IslandHost: NSView {
    var onEnter: () -> Void = {}
    var onClick: () -> Void = {}
    var onDrag: (Bool) -> Void = { _ in }
    var onDrop: ([URL]) -> Void = { _ in }
    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Intake.types)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { onEnter() }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation {
        guard s.draggingSource == nil, Intake.canRead(s.draggingPasteboard) else { return [] }
        onDrag(true)
        return [.copy, .generic, .link].first { s.draggingSourceOperationMask.contains($0) } ?? []
    }
    override func draggingExited(_ s: NSDraggingInfo?) { onDrag(false) }
    override func draggingEnded(_ s: NSDraggingInfo) { onDrag(false) }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard Intake.canRead(s.draggingPasteboard) else { return false }
        let u = Intake.read(s.draggingPasteboard) { [weak self] in self?.onDrop($0) }
        if !u.isEmpty { onDrop(u) }
        return true
    }
}

final class FirstMouseHosting<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
}

@MainActor
final class IslandController {
    let island: Island
    let panel: IslandPanel
    let screen: NSRect
    let visible: NSRect
    private let top: CGFloat
    private var bag: Set<AnyCancellable> = []
    private var poll: Timer?
    private var shrink: DispatchWorkItem?
    private var toastEnd: DispatchWorkItem?
    private var peekStart: DispatchWorkItem?
    private var outside: Date?
    private var hub: Hub { .shared }

    init(_ s: NSScreen) {
        screen = s.frame
        visible = s.visibleFrame
        if s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
            island = Island(hasNotch: true, notch: NSSize(width: r.minX - l.maxX, height: s.safeAreaInsets.top))
            top = s.frame.maxY
        } else {
            island = Island(
                hasNotch: false, notch: NSSize(width: Prefs.pillSize, height: Prefs.pillSize > 150 ? 30 : Prefs.pillSize < 120 ? 22 : 26))
            top = s.frame.maxY - 3 - Prefs.topOffset
        }
        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if Prefs.overFullScreen { panel.collectionBehavior.insert(.fullScreenAuxiliary) }
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.title = appName
        panel.onCancel = { [weak self] in self?.handle(.close) }

        let host = IslandHost(frame: .zero)
        island.onAnswer = { [weak self] in self?.hideToast() }
        let view = FirstMouseHosting(
            rootView: IslandView(island: island, media: hub.media, timer: hub.timer, act: { [weak self] in self?.handle($0) }))
        view.sizingOptions = []
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)
        host.onEnter = { [weak self] in self?.entered() }
        host.onDrag = { [weak self] on in self?.dragging(on) }
        host.onDrop = { [weak self] u in
            self?.hub.tray.add(u)
            self?.island.tab = .files
        }
        panel.contentView = host
        panel.setFrame(frame(for: .closed), display: false)
        panel.orderFrontRegardless()

        // Wings grow and shrink with music and the timer.
        hub.media.$track.map { $0?.playing == true }.removeDuplicates().combineLatest(
            hub.timer.$end.map { $0 != nil }, hub.timer.$left.map { $0 > 0 }
        )
        .dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.settle() }.store(in: &bag)
    }

    func close() {
        poll?.invalidate()
        resting?.invalidate()
        panel.orderOut(nil)
        bag = []
    }

    /// Where the pointer is. Tests put it where they need it.
    static var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private var resting: Timer?
    private var wing: CGFloat { island.wing(music: hub.media.playing, timer: hub.timer.active) }
    func frame(for m: Island.Mode) -> NSRect {
        let s = island.size(m, wing: wing)
        return NSRect(x: screen.midX - s.width / 2, y: top - s.height, width: s.width, height: s.height)
    }

    enum Act { case open(Tab?), close, tab(Tab) }
    private func handle(_ a: Act) {
        switch a {
        case .open(let t): open(t)
        case .tab(let t): withAnimation(Look.move) { island.tab = t }
        case .close: close(animated: true)
        }
    }

    func open(_ t: Tab? = nil) {
        if let t { island.tab = t } else if island.mode != .open { island.tab = hub.media.playing ? .music : .home }
        hub.sound.listOutputs()
        hub.agenda.refresh()
        hub.weather.refresh()
        hub.tray.prune()
        hub.sound.readMic()
        if Prefs.haptics, island.mode != .open { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        set(.open)
    }

    /// The window is only as large as what is shown, so clicks beside it always reach the app underneath.
    func set(_ m: Island.Mode) {
        shrink?.cancel()
        peekStart?.cancel()
        let target = frame(for: m)
        panel.setFrame(panel.frame.union(target), display: true)
        withAnimation(Look.move) { island.mode = m }
        Escape.refresh()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.setFrame(self.frame(for: self.island.mode), display: true)
            }
        }
        shrink = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        outside = nil
        if m == .closed { settleDown() }
        if m == .closed {
            poll?.invalidate()
            poll = nil
        } else if poll == nil {
            let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.watchPointer() } }
            RunLoop.main.add(t, forMode: .common)
            poll = t
        }
    }
    private func settle() { set(island.mode) }

    /// A reminder is seen in every app, also where Perch otherwise hides and over full-screen ones.
    private(set) var lifted = false
    func lift() {
        guard !lifted else { return }
        lifted = true
        panel.collectionBehavior.insert(.fullScreenAuxiliary)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }
    private func settleDown() {
        guard lifted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.lifted, self.island.mode == .closed else { return }
            self.lifted = false
            if !Prefs.overFullScreen { self.panel.collectionBehavior.remove(.fullScreenAuxiliary) }
            Away.shared.apply()
        }
    }

    func entered() {
        guard island.mode == .closed, resting == nil else { return }
        peekStart?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.island.mode == .closed, self.resting == nil, self.onNotch
                else { return }
                if Prefs.openOnHover { self.open() } else { self.set(.peek) }
            }
        }
        peekStart = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (Prefs.openOnHover ? Prefs.hoverDelay : 0.08), execute: w)
    }

    private func watchPointer() {
        guard island.mode == .peek || island.mode == .open, !island.pinned, !island.dropping, NSEvent.pressedMouseButtons == 0 else {
            outside = nil
            return
        }
        if panel.isKeyWindow, panel.firstResponder is NSTextView {
            outside = nil
            return
        }  // typing
        if panel.isKeyWindow, island.tab == .medicine, Medicines.shared.draft != nil {
            outside = nil
            return
        }  // choosing times in a form
        // The very top row of the screen counts as inside.
        if frame(for: island.mode).insetBy(dx: -6, dy: -8).contains(Self.pointer()) {
            outside = nil
            return
        }
        if let o = outside {
            if Date().timeIntervalSince(o) > (island.mode == .open ? Prefs.closeDelay : 0.15) { set(.closed) }
        } else {
            outside = Date()
        }
    }

    private func dragging(_ on: Bool) {
        withAnimation(Look.move) { island.dropping = on }
        if on { open(.files) }
    }

    var opened: Bool { island.mode == .open && panel.alphaValue > 0 }
    func close(animated: Bool) {
        island.pinned = false
        if island.mode != .closed { set(.closed) }
        rest()
    }
    /// Someone who closes the notch with the pointer on it wants it closed, so pointing opens it again only after the pointer has left.
    private func rest() {
        resting?.invalidate()
        resting = nil
        guard onNotch else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.onNotch else {
                    t.invalidate()
                    self?.resting = nil
                    return
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        resting = t
    }
    private var onNotch: Bool { frame(for: .closed).insetBy(dx: 0, dy: -1).contains(Self.pointer()) }
    func hideToast() { if island.mode == .toast { set(.closed) } }
    /// A word of feedback in the header of the open panel.
    func flash(_ s: String) {
        island.notice = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in MainActor.assumeIsolated { self?.island.notice = nil } }
    }

    // MARK: dragging a window here
    var snapArea: NSRect { frame(for: .snap) }
    func nearNotch(_ p: NSPoint) -> Bool { frame(for: .closed).insetBy(dx: -50, dy: -14).contains(p) }
    func beginSnap() {
        island.zone = nil
        set(.snap)
    }
    func aimSnap(_ p: NSPoint) {
        let z = Self.zone(at: p, in: snapArea)
        if z != island.zone { withAnimation(.easeOut(duration: 0.1)) { island.zone = z } }
    }
    func endSnap() {
        set(.closed)
        island.zone = nil
    }
    static func zone(at p: NSPoint, in r: NSRect) -> Snap? {
        guard r.insetBy(dx: 0, dy: -10).contains(p) else { return nil }
        let i = Int(floor((p.x - (r.midX - Island.zoneWidth * CGFloat(Snap.zones.count) / 2)) / Island.zoneWidth))
        return Snap.zones.indices.contains(i) ? Snap.zones[i] : nil
    }

    func show(_ t: Toast, for seconds: TimeInterval = 2.2) {
        guard island.mode == .closed || island.mode == .toast || island.mode == .peek else { return }
        toastEnd?.cancel()
        if island.mode == .toast, island.toast?.level == nil, t.level == nil, island.toast?.long == nil, t.long == nil,
            t.due.isEmpty, island.toast?.due.isEmpty ?? true
        {
            island.toast = t
        } else {
            withAnimation(Look.move) { island.toast = t }
            set(.toast)
        }
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { if self?.island.mode == .toast { self?.set(.closed) } } }
        toastEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds * (t.choices.isEmpty ? Prefs.popupTime : 1), execute: w)
    }
}

/// One notch per display.
@MainActor
final class Islands {
    static let shared = Islands()
    private(set) var all: [IslandController] = []

    func rebuild() {
        all.forEach { $0.close() }
        let s = NSScreen.screens
        let hidden = Prefs.hiddenDisplays
        let seen = s.filter { !hidden.contains($0.localizedName) }
        let chosen = Prefs.allDisplays ? (seen.isEmpty ? s : seen) : [s.first { $0.safeAreaInsets.top > 0 } ?? s.first].compactMap { $0 }
        all = chosen.map(IslandController.init)
        Away.shared.apply()
    }
    /// The one on the display being used.
    var active: IslandController? { all.first { $0.screen.contains(NSEvent.mouseLocation) } ?? all.first }
    func show(_ t: Toast, for s: TimeInterval = 2.2) {
        if Prefs.popupEverywhere, t.choices.isEmpty { all.forEach { $0.show(t, for: s) } } else { active?.show(t, for: s) }
    }
}
