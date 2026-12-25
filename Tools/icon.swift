// Draws the app's icon: xcrun swift Tools/icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import AppKit
let n = 1024
let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func rgb(_ r: Double, _ g: Double, _ b: Double) -> CGColor { CGColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: 1) }
let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [rgb(150, 8, 30), rgb(208, 22, 48)] as CFArray, locations: [0, 1])!
c.drawLinearGradient(g, start: .init(x: 0, y: 0), end: .init(x: 0, y: 1024), options: [])
// the building
c.setFillColor(rgb(255, 255, 255)); c.setStrokeColor(rgb(255, 255, 255)); c.setLineJoin(.round); c.setLineWidth(56)
let h = CGMutablePath()
h.move(to: .init(x: 512, y: 826)); h.addLine(to: .init(x: 846, y: 530)); h.addLine(to: .init(x: 762, y: 530)); h.addLine(to: .init(x: 762, y: 226))
h.addLine(to: .init(x: 262, y: 226)); h.addLine(to: .init(x: 262, y: 530)); h.addLine(to: .init(x: 178, y: 530)); h.closeSubpath()
c.addPath(h); c.drawPath(using: .fillStroke)
// the fire in it
c.setFillColor(rgb(200, 20, 45))
let f = CGMutablePath()
f.move(to: .init(x: 530, y: 668))
f.addCurve(to: .init(x: 652, y: 384), control1: .init(x: 548, y: 570), control2: .init(x: 652, y: 510))
f.addCurve(to: .init(x: 512, y: 246), control1: .init(x: 652, y: 300), control2: .init(x: 590, y: 246))
f.addCurve(to: .init(x: 372, y: 384), control1: .init(x: 434, y: 246), control2: .init(x: 372, y: 300))
f.addCurve(to: .init(x: 432, y: 520), control1: .init(x: 372, y: 440), control2: .init(x: 396, y: 486))
f.addCurve(to: .init(x: 470, y: 452), control1: .init(x: 436, y: 490), control2: .init(x: 448, y: 466))
f.addCurve(to: .init(x: 530, y: 668), control1: .init(x: 476, y: 540), control2: .init(x: 540, y: 580))
c.addPath(f); c.fillPath()
c.setFillColor(rgb(255, 255, 255))
let i = CGMutablePath()
i.move(to: .init(x: 520, y: 430))
i.addCurve(to: .init(x: 574, y: 336), control1: .init(x: 530, y: 396), control2: .init(x: 574, y: 380))
i.addCurve(to: .init(x: 512, y: 276), control1: .init(x: 574, y: 300), control2: .init(x: 548, y: 276))
i.addCurve(to: .init(x: 450, y: 336), control1: .init(x: 476, y: 276), control2: .init(x: 450, y: 300))
i.addCurve(to: .init(x: 520, y: 430), control1: .init(x: 450, y: 376), control2: .init(x: 500, y: 390))
c.addPath(i); c.fillPath()
try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
