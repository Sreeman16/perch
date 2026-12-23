import Metal
import QuartzCore
import SwiftUI

/// Changes how strongly colours are sent to the display. macOS undoes it by itself when Perch quits.
@MainActor
final class Tone: ObservableObject {
    static let shared = Tone()
    struct Display: Identifiable { let id: CGDirectDisplayID, name: String, builtIn: Bool, extra: Bool }
    @Published private(set) var dim: [CGDirectDisplayID: Double] = [:]
    @Published private(set) var boost = 0.0
    private var clean: [CGDirectDisplayID: [[CGGammaValue]]] = [:], glow: [CGDirectDisplayID: NSPanel] = [:], clock: Timer?
    static func displays() -> [Display] {
        NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map {
                Display(
                    id: $0.uint32Value, name: s.localizedName, builtIn: CGDisplayIsBuiltin($0.uint32Value) != 0,
                    extra: s.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5)
            }
        }
    }
    nonisolated static func scaled(_ t: [CGGammaValue], _ k: Double) -> [CGGammaValue] { t.map { min(2, max(0, $0 * Float(k))) } }

    /// Other refresh rates at the same size.
    static func rates(_ id: CGDirectDisplayID) -> [(hz: Int, mode: CGDisplayMode, now: Bool)] {
        guard let m = CGDisplayCopyDisplayMode(id) else { return [] }
        var out: [Int: CGDisplayMode] = [:]
        for x in (CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode])
            ?? []
        where x.width == m.width && x.height == m.height && x.pixelWidth == m.pixelWidth && x.isUsableForDesktopGUI() && x.refreshRate > 1 {
            out[Int(x.refreshRate.rounded())] = x
        }
        return out.sorted { $0.key > $1.key }.prefix(6).map { ($0.key, $0.value, $0.key == Int(m.refreshRate.rounded())) }
    }
    static func use(_ m: CGDisplayMode, _ id: CGDirectDisplayID) {
        var c: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&c) == .success else { return NSSound.beep() }
        CGConfigureDisplayWithDisplayMode(c, id, m, nil)
        if CGCompleteDisplayConfiguration(c, .forSession) != .success { NSSound.beep() }
    }

    /// 1 is normal and 0.2 is the darkest, so the screen can always be read.
    func setDim(_ v: Double, _ id: CGDirectDisplayID) {
        dim[id] = min(max(v, 0.2), 1)
        apply()
    }
    func setBoost(_ v: Double) {
        boost = min(max(v, 0), 1)
        if boost > 0 {
            light()
        } else {
            glow.values.forEach { $0.orderOut(nil) }
            glow = [:]
            clock?.invalidate()
            clock = nil
        }
        apply()
    }
    func reset() {
        dim = [:]
        setBoost(0)
        CGDisplayRestoreColorSyncSettings()
        clean = [:]
    }
    private func original(_ id: CGDirectDisplayID) -> [[CGGammaValue]]? {
        if let c = clean[id] { return c }
        let n = Int(CGDisplayGammaTableCapacity(id))
        var r = [CGGammaValue](repeating: 0, count: n)
        var g = r
        var b = r
        var m: UInt32 = 0
        guard n > 0, CGGetDisplayTransferByTable(id, UInt32(n), &r, &g, &b, &m) == .success, m > 0 else { return nil }
        clean[id] = [r, g, b].map { Array($0.prefix(Int(m))) }
        return clean[id]
    }
    private func apply() {
        for d in Self.displays() {
            var k = dim[d.id] ?? 1
            if d.extra, boost > 0,
                let s = NSScreen.screens.first(where: {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == d.id
                })
            {
                k *= 1 + (min(1.6, max(1, Double(s.maximumExtendedDynamicRangeColorComponentValue))) - 1) * boost
            }
            guard k != 1 || clean[d.id] != nil, let t = original(d.id) else { continue }
            let v = t.map { Self.scaled($0, k) }
            CGSetDisplayTransferByTable(d.id, UInt32(v[0].count), v[0], v[1], v[2])
        }
    }
    /// macOS only opens the brighter range while something on screen asks for it, so this shows a tiny bright dot.
    private func light() {
        guard let g = MTLCreateSystemDefaultDevice(), let q = g.makeCommandQueue() else { return }
        for s in NSScreen.screens where s.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.5 {
            guard let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value, glow[id] == nil else {
                continue
            }
            let p = IslandPanel(
                contentRect: NSRect(x: s.frame.minX, y: s.frame.maxY - 1, width: 1, height: 1),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .screenSaver
            p.ignoresMouseEvents = true
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            let l = CAMetalLayer()
            l.device = g
            l.pixelFormat = .rgba16Float
            l.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            l.wantsExtendedDynamicRangeContent = true
            l.drawableSize = CGSize(width: 2, height: 2)
            l.isOpaque = false
            let v = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
            v.wantsLayer = true
            v.layer = l
            p.contentView = v
            p.orderFrontRegardless()
            if let d = l.nextDrawable(), let b = q.makeCommandBuffer() {
                let r = MTLRenderPassDescriptor()
                r.colorAttachments[0].texture = d.texture
                r.colorAttachments[0].loadAction = .clear
                r.colorAttachments[0].storeAction = .store
                r.colorAttachments[0].clearColor = MTLClearColor(red: 4, green: 4, blue: 4, alpha: 1)
                b.makeRenderCommandEncoder(descriptor: r)?.endEncoding()
                b.present(d)
                b.commit()
            }
            glow[id] = p
        }
        // The range grows over a second or two, and changes with the brightness.
        if clock == nil {
            clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { Tone.shared.apply() } }
        }
    }
}

struct DisplaysTab: View {
    @ObservedObject private var tone = Tone.shared
    @ObservedObject private var monitors = Monitors.shared
    @State private var list = Tone.displays()
    @State private var light = Switches.builtIn.flatMap(Switches.brightness).map(Double.init)
    var body: some View {
        VStack(spacing: 8) {
            Rows {
                ForEach(list) { d in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(d.name).font(.system(size: 13, weight: .semibold))
                        if d.builtIn, let l = light {
                            line("sun.max.fill", "Brightness", l) {
                                light = $0
                                Switches.setBrightness(Float($0), d.id)
                            }
                        }
                        if !d.builtIn, let l = monitors.level[d.id] { line("sun.max.fill", "Brightness", l) { monitors.set($0, d.id) } }
                        line("moon.fill", "Extra dim", (1 - (tone.dim[d.id] ?? 1)) / 0.8) { tone.setDim(1 - $0 * 0.8, d.id) }
                        let r = Tone.rates(d.id)
                        if r.count > 1 {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12)).frame(width: 18)
                                Text("Refresh rate").font(.system(size: 12)).foregroundStyle(Look.dim).frame(width: 84, alignment: .leading)
                                ForEach(r, id: \.hz) { x in
                                    OptionPill("\(x.hz) Hz", on: x.now) {
                                        Tone.use(x.mode, d.id)
                                        list = Tone.displays()
                                    }
                                }
                            }
                        }
                        if d.extra { line("sun.max.trianglebadge.exclamationmark", "Extra bright", tone.boost) { tone.setBoost($0) } }
                    }.padding(12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.card))
                }
            }
            HStack {
                Text("Extra brightness uses more battery and makes the screen warmer to the touch.").font(.system(size: 12))
                    .foregroundStyle(Look.dim)
                Spacer()
                Pill("Back to Normal") { tone.reset() }
            }
        }.onAppear { monitors.update() }
    }
    private func line(_ s: String, _ t: String, _ v: Double, _ f: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: s).font(.system(size: 12)).frame(width: 18)
            Text(t).font(.system(size: 12)).foregroundStyle(Look.dim).frame(width: 84, alignment: .leading)
            Track(value: v) { x, _ in f(x) }.accessibilityLabel(t)
        }
    }
}
