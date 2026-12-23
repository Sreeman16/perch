import SwiftUI

/// Marking up a screenshot.
struct Mark: Identifiable {
    enum Kind: String, CaseIterable {
        case arrow, box, pen, highlight, hide, text
        var symbol: String {
            [
                "arrow": "arrow.up.right", "box": "rectangle", "pen": "scribble", "highlight": "highlighter", "hide": "eye.slash",
                "text": "textformat",
            ][rawValue]!
        }
        var label: String {
            ["arrow": "Arrow", "box": "Box", "pen": "Draw", "highlight": "Highlight", "hide": "Hide", "text": "Text"][rawValue]!
        }
    }
    let id = UUID()
    var kind: Kind, points: [CGPoint], color: NSColor, text = ""
    var rect: CGRect {
        guard let a = points.first, let b = points.last else { return .zero }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Points are in the picture's pixels, measured from the top left.
    static func draw(_ marks: [Mark], on i: CGImage) -> CGImage? {
        let w = i.width
        let h = i.height
        guard
            let c = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: i.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: CGFloat(h))
        c.scaleBy(x: 1, y: -1)
        let line = max(3, CGFloat(max(w, h)) / 350)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        for m in marks {
            c.setStrokeColor(m.color.cgColor)
            c.setFillColor(m.color.cgColor)
            c.setLineWidth(line)
            guard let a = m.points.first, let b = m.points.last else { continue }
            switch m.kind {
            case .arrow:
                let d = atan2(b.y - a.y, b.x - a.x)
                let l = line * 5
                c.move(to: a)
                c.addLine(to: b)
                c.strokePath()
                for s in [2.6, -2.6] {
                    c.move(to: b)
                    c.addLine(to: CGPoint(x: b.x + cos(d + s) * l, y: b.y + sin(d + s) * l))
                }
                c.strokePath()
            case .box: c.stroke(m.rect)
            case .pen:
                c.addLines(between: m.points)
                c.strokePath()
            case .highlight:
                c.saveGState()
                c.setBlendMode(.multiply)
                c.setFillColor(NSColor.systemYellow.withAlphaComponent(0.6).cgColor)
                c.fill(m.rect)
                c.restoreGState()
            case .hide:
                c.setFillColor(NSColor.black.cgColor)
                c.fill(m.rect)  // solid, so nothing can be recovered
            case .text:
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
                (m.text as NSString).draw(
                    at: a, withAttributes: [.font: NSFont.systemFont(ofSize: line * 6, weight: .semibold), .foregroundColor: m.color])
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        return c.makeImage()
    }
}

@MainActor
enum Markup {
    private static var windows: [NSWindow] = []
    static func open(_ u: URL) {
        guard let i = NSImage(contentsOf: u)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let s = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let k = min(1, s.width * 0.7 / CGFloat(i.width), s.height * 0.7 / CGFloat(i.height))
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: max(620, CGFloat(i.width) * k), height: max(300, CGFloat(i.height) * k + 56)),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = u.lastPathComponent
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: .darkAqua)
        w.contentView = NSHostingView(rootView: MarkupView(image: i, url: u) { [weak w] in w?.close() })
        w.center()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        windows.removeAll { !$0.isVisible }
        windows.append(w)
    }
}

struct MarkupView: View {
    let image: CGImage, url: URL, done: () -> Void
    @State private var marks: [Mark] = []
    @State private var tool = Mark.Kind.arrow
    @State private var live: Mark?
    @State private var note = ""
    private var shown: NSImage {
        let i = Mark.draw(marks + (live.map { [$0] } ?? []), on: image) ?? image
        return NSImage(cgImage: i, size: NSSize(width: i.width, height: i.height))
    }

    @AppStorage("watermark") private var stamp = false
    private var finished: CGImage? { Mark.draw(marks, on: image).map { stamp ? Watermark.saved.put(on: $0) : $0 } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Mark.Kind.allCases, id: \.self) { k in Round(k.symbol, k.label, on: tool == k, side: 32) { tool = k } }
                if tool == .text { TextField("Text to add", text: $note).textFieldStyle(.roundedBorder).frame(width: 150) }
                Spacer()
                Round("signature", stamp ? "Leave out the watermark" : "Add your watermark", on: stamp, side: 32) {
                    stamp.toggle()
                    if stamp, Watermark.saved.text.isEmpty, Watermark.saved.image == nil { SettingsWindow.show(.capture) }
                }
                Round("arrow.uturn.backward", "Undo", side: 32) { _ = marks.popLast() }
                Pill("Copy") {
                    let b = NSPasteboard.general
                    b.clearContents()
                    if let i = finished { b.writeObjects([NSImage(cgImage: i, size: NSSize(width: i.width, height: i.height))]) }
                    done()
                }
                Pill("Save") { save() }
            }
            .padding(.horizontal, 14).frame(height: 56)
            GeometryReader { g in
                let k = min(g.size.width / CGFloat(image.width), g.size.height / CGFloat(image.height))
                let w = CGFloat(image.width) * k
                let h = CGFloat(image.height) * k
                Image(nsImage: shown).resizable().frame(width: w, height: h)
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { v in
                            let p = CGPoint(x: v.location.x / k, y: v.location.y / k)
                            let s = CGPoint(x: v.startLocation.x / k, y: v.startLocation.y / k)
                            if tool == .pen {
                                if live == nil { live = Mark(kind: .pen, points: [s], color: .systemRed) }
                                live?.points.append(p)
                            } else {
                                live = Mark(
                                    kind: tool, points: tool == .text ? [p] : [s, p], color: .systemRed, text: note.isEmpty ? "Text" : note)
                            }
                        }.onEnded { _ in
                            if let l = live, l.kind == .text || l.points.count > 2 || l.rect.width + l.rect.height > 6 { marks.append(l) }
                            live = nil
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.black)
    }
    private func save() {
        guard let i = finished, let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { return }
        do {
            try d.write(to: url, options: .atomic)
            done()
        } catch { showAlert("The picture couldn’t be saved", error.localizedDescription) }
    }
}
