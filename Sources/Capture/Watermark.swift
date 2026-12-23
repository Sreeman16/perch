import SwiftUI
import UniformTypeIdentifiers

struct Watermark: Equatable {
    enum Spot: String, CaseIterable {
        case topLeft = "Top left", top = "Top", topRight = "Top right", left = "Left", center = "Center", right = "Right", bottomLeft =
            "Bottom left", bottom = "Bottom", bottomRight = "Bottom right"
        var at: (x: CGFloat, y: CGFloat) {
            let i = Spot.allCases.firstIndex(of: self)!
            return (CGFloat(i % 3) / 2, 1 - CGFloat(i / 3) / 2)
        }
    }
    var text = "", image: String?, spot = Spot.bottomRight, size = 6.0, opacity = 60.0, turn = 0.0, color = NSColor.white
    static var saved: Watermark {
        let d = Prefs.d
        func n(_ k: String, _ f: Double) -> Double { (d.object(forKey: k) as? Double) ?? f }
        return Watermark(
            text: d.string(forKey: "watermarkText") ?? "", image: d.string(forKey: "watermarkImage").flatMap { $0.isEmpty ? nil : $0 },
            spot: Spot(rawValue: d.string(forKey: "watermarkSpot") ?? "") ?? .bottomRight, size: n("watermarkSize", 6),
            opacity: n("watermarkOpacity", 60), turn: n("watermarkTurn", 0),
            color: ["black": .black, "red": .systemRed][d.string(forKey: "watermarkColor") ?? ""] ?? .white)
    }
    /// Size is a share of the picture's shorter side.
    func put(on i: CGImage) -> CGImage {
        let w = CGFloat(i.width)
        let h = CGFloat(i.height)
        let side = min(w, h)
        let tall = side * size / 100
        let mark = image.flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let words = NSAttributedString(
            string: text, attributes: [.font: NSFont.systemFont(ofSize: max(4, tall * 0.8), weight: .semibold), .foregroundColor: color])
        guard mark != nil || !text.isEmpty,
            let c = CGContext(
                data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: i.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return i }
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        c.interpolationQuality = .high
        let z = mark.map { CGSize(width: tall * 2 * CGFloat($0.width) / CGFloat($0.height), height: tall * 2) } ?? words.size()
        let a = turn * .pi / 180
        let box = CGSize(width: abs(z.width * cos(a)) + abs(z.height * sin(a)), height: abs(z.width * sin(a)) + abs(z.height * cos(a)))
        let pad = side * 0.03
        func place(_ k: CGFloat, _ full: CGFloat, _ b: CGFloat) -> CGFloat { pad + b / 2 + k * (full - 2 * pad - b) }
        c.translateBy(x: place(spot.at.x, w, box.width), y: place(spot.at.y, h, box.height))
        c.rotate(by: a)
        c.setAlpha(opacity / 100)
        if let mark {
            c.draw(mark, in: CGRect(x: -z.width / 2, y: -z.height / 2, width: z.width, height: z.height))
        } else {
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            words.draw(at: NSPoint(x: -z.width / 2, y: -z.height / 2))
            NSGraphicsContext.restoreGraphicsState()
            c.endTransparencyLayer()
        }
        return c.makeImage() ?? i
    }
}

struct WatermarkSettings: View {
    @AppStorage("watermark") private var on = false
    @AppStorage("watermarkText") private var text = ""
    @AppStorage("watermarkImage") private var image = ""
    @AppStorage("watermarkSpot") private var spot = Watermark.Spot.bottomRight.rawValue
    @AppStorage("watermarkColor") private var color = "white"
    @AppStorage("watermarkSize") private var size = 6.0
    @AppStorage("watermarkOpacity") private var opacity = 60.0
    @AppStorage("watermarkTurn") private var turn = 0.0
    private static let sample: CGImage = {
        let c = CGContext(
            data: nil, width: 960, height: 480, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(red: 0.36, green: 0.4, blue: 0.46, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 960, height: 480))
        return c.makeImage()!
    }()
    var body: some View {
        Section {
            Toggle(isOn: $on) {
                Text("Watermark")
                Text("Added when you copy or save from the screenshot editor.")
            }
            if on {
                TextField("Text", text: $text, prompt: Text("Your name"))
                LabeledContent("Picture") {
                    if !image.isEmpty {
                        Text(URL(fileURLWithPath: image).lastPathComponent).lineLimit(1)
                        Button("Remove") { image = "" }
                    }
                    Button("Choose…") {
                        let p = NSOpenPanel()
                        p.allowedContentTypes = [.image]
                        if p.runModal() == .OK, let u = p.url { image = u.path }
                    }
                }
                Picker("Position", selection: $spot) {
                    ForEach(Watermark.Spot.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }
                Picker("Color", selection: $color) {
                    Text("White").tag("white")
                    Text("Black").tag("black")
                    Text("Red").tag("red")
                }.disabled(!image.isEmpty)
                Slider(value: $size, in: 2...25) { Text("Size") }
                Slider(value: $opacity, in: 10...100) { Text("Strength") }
                Slider(value: $turn, in: -90...90) { Text("Angle") }
                Image(
                    nsImage: NSImage(
                        cgImage: Watermark(
                            text: text.isEmpty ? "Your name" : text, image: image.isEmpty ? nil : image,
                            spot: .init(rawValue: spot) ?? .bottomRight, size: size, opacity: opacity, turn: turn,
                            color: ["black": .black, "red": .systemRed][color] ?? .white
                        ).put(on: Self.sample), size: NSSize(width: 480, height: 240))
                )
                .resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("Preview")
            }
        }
    }
}
