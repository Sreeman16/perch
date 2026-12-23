// Turns the artwork into a Mac icon: 824 points of artwork inside 1024, cut to the shape it was drawn with.
//   swift make_icon.swift <artwork.png> <body.svg> <out.png>
import Cocoa
let a = CommandLine.arguments
let S = 1024
let side: CGFloat = 824
let art = NSImage(contentsOfFile: a[1])!
let body = NSImage(contentsOfFile: a[2])!
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: S, pixelsHigh: S, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
let c = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = c
c.imageInterpolation = .high
let r = NSRect(x: (CGFloat(S) - side) / 2, y: (CGFloat(S) - side) / 2, width: side, height: side)
art.draw(in: r, from: .zero, operation: .copy, fraction: 1)
body.draw(in: r, from: .zero, operation: .destinationIn, fraction: 1)
c.flushGraphics()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[3]))
