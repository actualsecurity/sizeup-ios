import SizeUpKit
import UIKit

/// The map's light: the signs keep their shapes and take these colours.
enum MapTheme: String, CaseIterable { case day, night }

/// A hydrant as the map marks it: its class as a letter, never by colour alone.
struct MapHydrant: Hashable {
    var rating: String?
    var isNearest = false, isOut = false, isRestricted = false, isAssumed = false
}

extension MapHydrant {
    init(_ sign: HydrantSign) {
        self.init(rating: sign.rating, isNearest: sign.isLeast, isOut: sign.isOut, isRestricted: sign.isRestricted, isAssumed: sign.isAssumed)
    }
}

/// What rides on a rig's pill, before its code.
enum RigPart: String, CaseIterable {
    /// Points north: turn it by the rig's heading.
    case arrow
    case truck, chiefCar, privateCar
}

/// Every sign on the maps, one family: round shapes, one line weight, a white rim, all drawn from paths.
enum MapIcon: Hashable {
    /// A circle with a tail: the tip of the tail is the place, so it is anchored at the bottom. Quiet: nothing to rush to.
    case call(MapCallKind, isQuiet: Bool, side: PinSide = .above)
    case rigPart(RigPart)
    case hydrant(MapHydrant)
    /// Zoomed out: one light blue, no letter.
    case hydrantFar(isOut: Bool)
    case closure, firehouse
    case site(PreplanKind)
    case road(MapLayers.Kind, label: String)

    /// For a map style's list of images: the same sign has the same name.
    var name: String {
        switch self {
        case .call(let kind, let isQuiet, let side): "call-\(kind)" + (isQuiet ? "-quiet" : "") + (side == .above ? "" : "-\(side.rawValue)")
        case .rigPart(let part): "rig-\(part)"
        case .hydrant(let h):
            (["hydrant", h.rating ?? "x"] + [(h.isNearest, "nearest"), (h.isOut, "out"), (h.isRestricted, "restricted"), (h.isAssumed, "assumed")]
                .filter(\.0).map(\.1)).joined(separator: "-")
        case .hydrantFar(let isOut): "hydrant-far" + (isOut ? "-out" : "")
        case .closure: "closure"
        case .firehouse: "firehouse"
        case .site(let kind): "site-\(kind.rawValue)"
        case .road(let kind, let label): "road-\(kind)-\(label)"
        }
    }

    /// `side` is the sign's height in points; nil: its own.
    func image(_ theme: MapTheme, side: CGFloat? = nil) -> UIImage {
        let paint = Paint(theme)
        let image = switch self {
        case .call(let kind, let isQuiet, let side): paint.call(kind, isQuiet: isQuiet, side: side)
        case .rigPart(let part): paint.rigPart(part)
        case .hydrant(let hydrant): paint.hydrant(hydrant)
        case .hydrantFar(let isOut): paint.hydrantFar(isOut: isOut)
        case .closure: paint.disc(32, fill: Paint.orange) { Paint.draw(.closure) }
        case .firehouse: paint.firehouse()
        case .site(let kind): paint.disc(30, fill: paint.slate) { Paint.draw(.site(kind)) }
        case .road(let kind, let label): paint.road(kind, label)
        }
        guard let side, side != image.size.height else { return image }
        let size = CGSize(width: image.size.width * side / image.size.height, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// The glyphs are SizeUpKit's (`MapGlyph`), paths on a 24 by 24 box.
private struct Paint {
    let theme: MapTheme
    init(_ theme: MapTheme) { self.theme = theme }

    private var isNight: Bool { theme == .night }

    static let red = rgb(0xE8101C), orange = rgb(0xE07800), amber = rgb(0xF5B83D), ink = rgb(0x111318)
    /// What is about a place and not about an emergency. A step lighter at night, to stand off the dark ground.
    static let outline = ink.withAlphaComponent(0.7)
    var slate: UIColor { Self.rgb(isNight ? 0x3A4453 : 0x1F2937) }

    static func rgb(_ hex: Int) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    // MARK: - The signs

    /// A round head and a point, the point below it, or to a side of it; the glyph upright either way.
    func call(_ kind: MapCallKind, isQuiet: Bool, side: PinSide = .above) -> UIImage {
        let fill = isQuiet ? slate : Self.red
        // (the head's corner in the picture, and how far the point below the head is turned round it)
        let (size, head, turn): (CGSize, CGPoint, CGFloat) = switch side {
        case .above: (CGSize(width: 46, height: 57), .zero, 0)
        case .below: (CGSize(width: 46, height: 57), CGPoint(x: 0, y: 11), .pi)
        case .left: (CGSize(width: 57, height: 46), .zero, -.pi / 2)
        case .right: (CGSize(width: 57, height: 46), CGPoint(x: 11, y: 0), .pi / 2)
        }
        return render(size) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            context.translateBy(x: head.x, y: head.y)
            let tail = Self.path("M14 41h18L23 56z")
            tail.apply(CGAffineTransform(translationX: 23, y: 23).rotated(by: turn).translatedBy(x: -23, y: -23))
            if !isNight {                                  // (the white point would be lost on a pale map)
                (tail.lineWidth, tail.lineJoinStyle) = (2, .round)
                Self.outline.setStroke()
                tail.stroke()
            }
            UIColor.white.setFill()
            tail.fill()
            disc(23, 23, outer: 23, fill: fill, rim: 3)
            Self.within(CGRect(x: 9, y: 9, width: 28, height: 28)) { Self.draw(.call(kind), on: fill) }
        }
    }

    func rigPart(_ part: RigPart) -> UIImage {
        render(CGSize(width: 24, height: 24)) {
            if let shape = MapGlyph.Rig(rawValue: part.rawValue) { Self.draw(.rig(shape)) }
        }
    }

    /// The classes' colours as the department knows them; grey when it isn't known. C is darker than a call's red.
    private static func classColor(_ rating: String?) -> UIColor {
        switch rating {
        case "AA": rgb(0x1277E1)
        case "A": rgb(0x12934A)
        case "B": rgb(0xE07800)
        case "C": rgb(0x8E0A1E)
        default: rgb(0x6B7280)
        }
    }

    func hydrant(_ h: MapHydrant) -> UIImage {
        let across: CGFloat = h.isNearest ? 36 : 28, badge: CGFloat = h.isNearest ? 20 : 17
        // (room around the disc, so that the letter sits on its shoulder and the hydrant still shows)
        let size = across + 20, middle = size / 2
        return render(CGSize(width: size, height: size)) {
            disc(middle, middle, outer: across / 2, fill: Self.classColor(h.isOut ? nil : h.rating), rim: 2.5, dash: h.isAssumed ? [4, 2.5] : [])
            let inner = across * 0.64
            Self.within(CGRect(x: middle - inner / 2, y: middle - inner / 2, width: inner, height: inner)) { Self.draw(.hydrant) }
            if h.isOut {
                bar(middle, reach: across * 0.33)
            } else if h.rating != nil || h.isAssumed {
                let letter = (h.rating ?? "") + (h.isAssumed ? "?" : "")
                Self.tag(letter, left: size - max(Self.tagWidth(letter, height: badge), badge + 4), top: 0, height: badge, fill: .white, ink: Self.ink)
            }
            if h.isRestricted, !h.isOut { Self.tag("!", left: 1, top: size - badge - 1, height: badge, fill: Self.amber, ink: Self.ink) }
        }
    }

    func hydrantFar(isOut: Bool) -> UIImage {
        render(CGSize(width: 24, height: 24)) {
            disc(12, 12, outer: 12, fill: Self.rgb(isOut ? 0x6B7280 : 0x5B9FE3), rim: 2.5)
            Self.within(CGRect(x: 5, y: 5, width: 14, height: 14)) { Self.draw(.hydrant) }
            if isOut { bar(12, reach: 7) }
        }
    }

    /// Out of service: one red bar, with the hydrant still to be seen under it.
    private func bar(_ middle: CGFloat, reach: CGFloat) {
        let (low, high) = (middle - reach, middle + reach)
        let line = "M\(low) \(high)L\(high) \(low)"
        Self.stroke(line, .white, width: 5.5)
        Self.stroke(line, Self.red, width: 3.5)
    }

    /// The website's (map-style.js, firehouseIcon): a white Maltese cross on a dark disc ringed in the department's red,
    /// the same by day and night.
    func firehouse() -> UIImage {
        render(CGSize(width: 28, height: 28)) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            // (drawn on the website's 56 box, at two pixels a point)
            context.scaleBy(x: 0.5, y: 0.5)
            context.translateBy(x: 28, y: 28)
            let disc = UIBezierPath(ovalIn: CGRect(x: -25, y: -25, width: 50, height: 50))
            UIColor(red: 12 / 255, green: 14 / 255, blue: 16 / 255, alpha: 0.94).setFill()
            disc.fill()
            Self.rgb(0xC8102E).setStroke()
            disc.lineWidth = 3
            disc.stroke()
            Self.rgb(0xF2F3F5).setFill()
            for _ in 0..<4 {
                Self.fill("M-3.5 -3L-10.5 -19L0 -14.5L10.5 -19L3.5 -3Z", Self.rgb(0xF2F3F5))
                context.rotate(by: .pi / 2)
            }
            Self.fill("M-4.5 0C-4.5 -2.5 -2.5 -4.5 0 -4.5C2.5 -4.5 4.5 -2.5 4.5 0C4.5 2.5 2.5 4.5 0 4.5C-2.5 4.5 -4.5 2.5 -4.5 0Z", Self.rgb(0xF2F3F5))
        }
    }

    /// A round mark: `paint` draws on the 24 box inside it.
    func disc(_ side: CGFloat, fill: UIColor, _ paint: () -> Void) -> UIImage {
        render(CGSize(width: side, height: side)) {
            disc(side / 2, side / 2, outer: side / 2, fill: fill, rim: 2.5)
            let inner = side * 0.64
            Self.within(CGRect(x: (side - inner) / 2, y: (side - inner) / 2, width: inner, height: inner), paint)
        }
    }

    /// A disc with its white rim, `outer` points from its middle to its edge; by day a thin dark line is round the white.
    private func disc(_ x: CGFloat, _ y: CGFloat, outer: CGFloat, fill: UIColor, rim: CGFloat, dash: [CGFloat] = []) {
        if !isNight { Self.circle(x, y, outer, fill: Self.outline) }
        Self.circle(x, y, outer - (isNight ? 0 : 1) - rim / 2, fill: fill, rim: .white, width: rim, dash: dash)
    }

    /// A mile as the website marks it: a small sign on the place and the number beside it, the railroad's to the west.
    private func milepost(_ words: String, isRail: Bool) -> UIImage {
        let colors = MapLookFile.shared.colors
        let halo = isNight ? UIColor(hex: "#15181B") : .white
        let ink = !isNight ? Self.ink : isRail ? UIColor(hex: colors.warn) : Self.rgb(0xE6E8EB)
        let font = UIFont.systemFont(ofSize: 12, weight: .bold)
        let text = (words as NSString).size(withAttributes: [.font: font])
        // (the sign in the middle, so that it is what sits on the place)
        let size = CGSize(width: 2 * (ceil(text.width) + 12), height: ceil(text.height) + 6), middle = CGPoint(x: size.width / 2, y: size.height / 2)
        return render(size) {
            if isRail {
                Self.circle(middle.x, middle.y, 3.5, fill: UIColor(hex: colors.warn), rim: halo, width: 1)
            } else {
                let sign = UIBezierPath(roundedRect: CGRect(x: middle.x - 5, y: middle.y - 5, width: 10, height: 10), cornerRadius: 2)
                Self.rgb(0x3FB86B).setFill()
                sign.fill()
                UIColor.white.setStroke()
                sign.lineWidth = 1.2
                sign.stroke()
            }
            let at = CGPoint(x: isRail ? middle.x - 7 - text.width : middle.x + 8, y: middle.y - text.height / 2)
            UIGraphicsGetCurrentContext()?.setLineJoin(.round)
            (words as NSString).draw(at: at, withAttributes: [.font: font, .strokeColor: halo, .strokeWidth: 26])
            (words as NSString).draw(at: at, withAttributes: [.font: font, .foregroundColor: ink])
        }
    }

    /// A pole's number on its yellow tag, as on the website and on Metro-North's own map.
    private func pole(_ words: String) -> UIImage {
        let colors = MapLookFile.shared.colors
        let letters: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor(hex: colors.poleInk)]
        let text = (words as NSString).size(withAttributes: letters)
        let size = CGSize(width: ceil(text.width) + 8, height: ceil(text.height) + 2)
        return render(size) {
            UIColor(hex: colors.poleTag).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3).fill()
            (words as NSString).draw(at: CGPoint(x: 4, y: 1), withAttributes: letters)
        }
    }

    func road(_ kind: MapLayers.Kind, _ label: String) -> UIImage {
        switch kind {
        case .highwayMilepost: return milepost(label, isRail: false)
        case .railMilepost: return milepost(String(localized: "MP \(label)"), isRail: true)
        case .pole: return pole(label)
        case .exit, .track: break
        }
        // (an exit's plate, or a track's round number)
        let green = Self.rgb(0x12603A), grey = Self.rgb(0x3F4652)
        let words = kind == .exit ? String(localized: "Exit \(label)") : label
        let (fill, ink, rim): (UIColor, UIColor, UIColor) = (kind == .exit ? green : grey, .white, .white)
        return render(CGSize(width: Self.tagWidth(words, height: 24), height: 24)) {
            // (a track's number is round, the rest are plates)
            let corner: CGFloat = kind == .track ? 12 : 6
            Self.tag(words, left: 0, top: 0, height: 24, fill: fill, ink: ink, rim: rim, corner: corner)
            if !isNight, rim == .white {
                let edge = UIBezierPath(roundedRect: CGRect(x: 0.5, y: 0.5, width: Self.tagWidth(words, height: 24) - 1, height: 23), cornerRadius: corner)
                Self.outline.setStroke()
                edge.stroke()
            }
        }
    }

    // MARK: - Drawing

    private func render(_ size: CGSize, _ paint: () -> Void) -> UIImage { UIGraphicsImageRenderer(size: size).image { _ in paint() } }

    /// The 24 box, stretched over `rect`.
    static func within(_ rect: CGRect, _ paint: () -> Void) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 24, y: rect.height / 24)
        paint()
        context.restoreGState()
    }

    static func draw(_ glyph: MapGlyph, _ mark: UIColor = .white, on ground: UIColor = .clear) {
        for layer in glyph.layers {
            let color = layer.ink == .mark ? mark : ground
            if let width = layer.width { stroke(layer.path, color, width: width) } else { fill(layer.path, color) }
        }
    }

    static func fill(_ data: String, _ color: UIColor) {
        let shape = path(data)
        shape.usesEvenOddFillRule = true                   // (a path inside another is a hole in it)
        color.setFill()
        shape.fill()
    }

    static func stroke(_ data: String, _ color: UIColor, width: CGFloat) {
        let shape = path(data)
        (shape.lineWidth, shape.lineCapStyle, shape.lineJoinStyle) = (width, .round, .round)
        color.setStroke()
        shape.stroke()
    }

    static func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, fill: UIColor, rim: UIColor? = nil, width: CGFloat = 0, dash: [CGFloat] = []) {
        let circle = UIBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        fill.setFill()
        circle.fill()
        guard let rim else { return }
        circle.lineWidth = width
        if !dash.isEmpty { circle.setLineDash(dash, count: dash.count, phase: 0) }
        rim.setStroke()
        circle.stroke()
    }

    static func tagWidth(_ words: String, height: CGFloat) -> CGFloat {
        max(height, ceil((words as NSString).size(withAttributes: [.font: font(height)]).width) + height * 0.6)
    }

    private static func font(_ height: CGFloat) -> UIFont { .systemFont(ofSize: height * 0.68, weight: .heavy) }

    /// A small plate with words, placed by its left or its right edge.
    static func tag(_ words: String, left: CGFloat? = nil, right: CGFloat = 0, top: CGFloat, height: CGFloat, fill: UIColor, ink: UIColor,
                    rim: UIColor = Paint.ink, corner: CGFloat? = nil) {
        let width = tagWidth(words, height: height)
        let box = CGRect(x: left ?? right - width, y: top, width: width, height: height)
        let plate = UIBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), cornerRadius: corner ?? height / 2)
        fill.setFill()
        plate.fill()
        rim.setStroke()
        plate.lineWidth = 1.5
        plate.stroke()
        let attributes: [NSAttributedString.Key: Any] = [.font: font(height), .foregroundColor: ink]
        let size = (words as NSString).size(withAttributes: attributes)
        (words as NSString).draw(at: CGPoint(x: box.midX - size.width / 2, y: box.midY - size.height / 2), withAttributes: attributes)
    }

    /// The part of SVG's path language the glyphs use: M L H V C S Z, absolute and relative.
    static func path(_ data: String) -> UIBezierPath {
        let path = UIBezierPath()
        var tokens: [String] = [], number = ""
        func end() {
            if !number.isEmpty { tokens.append(number) }
            number = ""
        }
        for character in data {
            if character.isNumber {
                number.append(character)
            } else if character == "." {
                if number.contains(".") { end() }          // ("1.5.7" is two numbers)
                number.append(character)
            } else if character == "-" {
                end()
                number.append(character)
            } else {
                end()
                if character.isLetter { tokens.append(String(character)) }
            }
        }
        end()

        var at = CGPoint.zero, start = CGPoint.zero, control: CGPoint?
        var command = "M", index = 0
        func next() -> CGFloat {
            defer { index += 1 }
            return index < tokens.count ? CGFloat(Double(tokens[index]) ?? 0) : 0
        }
        while index < tokens.count {
            if tokens[index].first?.isLetter == true {
                command = tokens[index]
                index += 1
            }
            let isRelative = command == command.lowercased()
            func point() -> CGPoint {
                let (x, y) = (next(), next())
                return isRelative ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y)
            }
            var second: CGPoint?
            switch command.uppercased() {
            case "M":
                at = point()
                start = at
                path.move(to: at)
                command = isRelative ? "l" : "L"           // (more pairs after a move are lines)
            case "L":
                at = point()
                path.addLine(to: at)
            case "H":
                let x = next()
                at.x = isRelative ? at.x + x : x
                path.addLine(to: at)
            case "V":
                let y = next()
                at.y = isRelative ? at.y + y : y
                path.addLine(to: at)
            case "C", "S":
                let first = command.uppercased() == "C" ? point() : control.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                let handle = point(), to = point()
                path.addCurve(to: to, controlPoint1: first, controlPoint2: handle)
                (at, second) = (to, handle)
            default:
                path.close()
                at = start
            }
            control = second
        }
        return path
    }
}
