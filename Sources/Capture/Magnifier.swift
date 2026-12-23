import CoreImage
import QuartzCore
import ScreenCaptureKit
import SwiftUI

/// A round lens that follows the pointer. The picture is enlarged with a sharp filter from full-resolution pixels.
@MainActor
final class Magnifier: NSObject, SCStreamOutput {
    static let shared = Magnifier()
    private var panel: IslandPanel?, layer = CALayer(), stream: SCStream?, clock: Timer?, display: CGDirectDisplayID = 0,
        moved = NSPoint(x: -1, y: -1), starting = false
    private let context = CIContext(options: [.cacheIntermediates: false])
    nonisolated(unsafe) private var latest: CVPixelBuffer?
    nonisolated(unsafe) private var fresh = false
    private let lock = NSLock()
    nonisolated static let side: CGFloat = 240
    var on: Bool { panel != nil }
    var showing: Bool { panel?.isVisible == true && layer.contents != nil }

    func toggle() {
        if on { return stop() }
        guard Access.screen else {
            Islands.shared.show(
                Toast(
                    symbol: "hand.raised.fill", title: "Allow Screen Recording", detail: "Then reopen \(appName) and try again",
                    color: .orange), for: 6)
            return Access.askScreen()
        }
        make()
        clock = Timer(timeInterval: 1 / 60, repeats: true) { _ in MainActor.assumeIsolated { Magnifier.shared.step() } }
        RunLoop.main.add(clock!, forMode: .common)
        step()
        Escape.refresh()
        Islands.shared.show(Toast(symbol: "plus.magnifyingglass", title: "Magnifier is on", detail: "Press Esc to turn it off"), for: 2.5)
    }
    func make() {
        let p = IslandPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .screenSaver
        p.ignoresMouseEvents = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        v.wantsLayer = true
        p.contentView = v
        layer = CALayer()
        layer.frame = v.bounds
        layer.cornerRadius = Self.side / 2
        layer.masksToBounds = true
        layer.borderWidth = 2
        layer.borderColor = NSColor.white.cgColor
        layer.backgroundColor = NSColor.black.cgColor
        v.layer?.addSublayer(layer)
        panel = p
    }
    func stop() {
        clock?.invalidate()
        clock = nil
        panel?.orderOut(nil)
        panel = nil
        let s = stream
        stream = nil
        display = 0
        Task { try? await s?.stopCapture() }
        lock.withLock { latest = nil }
    }

    /// The part of the screen under the lens, in pixels from the bottom left, with the pointer in the middle.
    nonisolated static func part(_ at: NSPoint, in s: NSRect, scale: CGFloat, zoom: CGFloat) -> CGRect {
        let w = side / zoom
        return CGRect(x: (at.x - s.minX - w / 2) * scale, y: (at.y - s.minY - w / 2) * scale, width: w * scale, height: w * scale)
    }
    nonisolated static func enlarge(_ i: CIImage, _ r: CGRect, to side: CGFloat) -> CIImage {
        let k = side / r.width
        return i.clampedToExtent().cropped(to: r.insetBy(dx: -8, dy: -8)).transformed(
            by: CGAffineTransform(translationX: -r.minX, y: -r.minY)
        )
        .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1]).applyingFilter(
            "CISharpenLuminance", parameters: [kCIInputSharpnessKey: 0.5]
        ).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
    }
    private func step() {
        let at = NSEvent.mouseLocation
        guard let p = panel, let s = NSScreen.screens.first(where: { NSMouseInRect(at, $0.frame, false) }),
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        else { return }
        if id != display, !starting { follow(id, s) }
        let (b, isNew): (CVPixelBuffer?, Bool) = lock.withLock {
            let r = (latest, fresh)
            fresh = false
            return r
        }
        guard at != moved || isNew else { return }
        moved = at
        p.setFrameOrigin(NSPoint(x: at.x - Self.side / 2, y: at.y - Self.side / 2))
        guard let b else { return }
        let px = CGFloat(CVPixelBufferGetWidth(b)) / s.frame.width
        let out = Self.side * s.backingScaleFactor
        let i = Self.enlarge(CIImage(cvPixelBuffer: b), Self.part(at, in: s.frame, scale: px, zoom: Prefs.lensZoom), to: out)
        if let c = context.createCGImage(i, from: CGRect(x: 0, y: 0, width: out, height: out)) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = s.backingScaleFactor
            layer.contents = c
            CATransaction.commit()
        }
        if !p.isVisible { p.orderFrontRegardless() }
    }
    private func follow(_ id: CGDirectDisplayID, _ s: NSScreen) {
        starting = true
        let old = stream
        stream = nil
        display = id
        Task { @MainActor in
            defer { starting = false }
            try? await old?.stopCapture()
            guard let c = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                let d = c.displays.first(where: { $0.displayID == id }), on
            else {
                if on {
                    stop()
                    NSSound.beep()
                }
                return
            }
            let g = SCStreamConfiguration()
            g.width = Int(s.frame.width * s.backingScaleFactor)
            g.height = Int(s.frame.height * s.backingScaleFactor)
            g.showsCursor = false
            g.captureResolution = .best
            g.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            g.pixelFormat = kCVPixelFormatType_32BGRA
            let n = SCStream(
                filter: SCContentFilter(
                    display: d, excludingApplications: c.applications.filter { $0.processID == getpid() }, exceptingWindows: []),
                configuration: g, delegate: nil)
            do {
                try n.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "perch.lens"))
                try await n.startCapture()
                if on, display == id { stream = n } else { try? await n.stopCapture() }
            } catch {
                stop()
                NSSound.beep()
            }
        }
    }
    nonisolated func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let i = CMSampleBufferGetImageBuffer(b) else { return }
        lock.withLock {
            latest = i
            fresh = true
        }
    }
}
