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
    case call(MapCallKind, isQuiet: Bool)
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
        case .call(let kind, let isQuiet): "call-\(kind)" + (isQuiet ? "-quiet" : "")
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
        case .call(let kind, let isQuiet): paint.call(kind, isQuiet: isQuiet)
        case .rigPart(let part): paint.rigPart(part)
        case .hydrant(let hydrant): paint.hydrant(hydrant)
        case .hydrantFar(let isOut): paint.hydrantFar(isOut: isOut)
        case .closure: paint.disc(32, fill: Paint.orange) { Paint.fill("M5 10h14v4H5z", .white) }
        case .firehouse: paint.firehouse()
        case .site(let kind): paint.disc(30, fill: paint.slate) { paint.site(kind) }
        case .road(let kind, let label): paint.road(kind, label)
        }
        guard let side, side != image.size.height else { return image }
        let size = CGSize(width: image.size.width * side / image.size.height, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}

/// Glyphs are paths on a 24 by 24 box.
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

    static let flame = "M12.6 1.5c.7 3.6-1 5.2-2.7 7.1C8.3 10.3 6 12.3 6 15.7 6 19.6 8.8 22.5 12.2 22.5s6.3-2.7 6.3-6.5c0-3.3-1.7-5.6-3-7-.2 1.5-.8 2.5-1.9 3.1.5-3.9-.1-7.7-1-10.6z"
    static let bolt = "M13.5 1.5 4.5 13.5h6L9 22.5l10-13h-6.5z"
    static let drop = "M12 2C12 2 5 10.5 5 15.2 5 19.1 8.1 22 12 22s7-2.9 7-6.8C19 10.5 12 2 12 2z"
    static let bell = "M12 3C8 3 6.8 6.2 6.8 10v5L4 18h16l-2.8-3v-5C17.2 6.2 16 3 12 3z"
    static let house = "M12 2.5 1.5 10H4v11.5h16V10h2.5zM7.5 12h9v9.5h-9zM8.5 13.5v1.8h7v-1.8zM8.5 16.5v1.8h7v-1.8z"
    static let hydrantShape = "M9.5 2h5v1.7C16 4.5 17 5.8 17.2 7.5H19v2.3h-1.7v2h2.5v4.7h-2.5V20H19v2H5v-2h1.7v-3.5H4.2v-4.7h2.5v-2H5V7.5h1.8C7 5.8 8 4.5 9.5 3.7z"

    // MARK: - The signs

    func call(_ kind: MapCallKind, isQuiet: Bool) -> UIImage {
        let fill = isQuiet ? slate : Self.red
        return render(CGSize(width: 46, height: 57)) {
            let tail = Self.path("M14 41h18L23 56z")
            if !isNight {                                  // (the white point would be lost on a pale map)
                (tail.lineWidth, tail.lineJoinStyle) = (2, .round)
                Self.outline.setStroke()
                tail.stroke()
            }
            UIColor.white.setFill()
            tail.fill()
            disc(23, 23, outer: 23, fill: fill, rim: 3)
            Self.within(CGRect(x: 9, y: 9, width: 28, height: 28)) { glyph(kind, on: fill) }
        }
    }

    private func glyph(_ kind: MapCallKind, on ground: UIColor) {
        switch kind {
        case .fire: Self.fill(Self.flame, .white)
        case .ems: Self.fill("M9.5 3h5v6.5H21v5h-6.5V21h-5v-6.5H3v-5h6.5z", .white)
        case .alarm:
            Self.fill(Self.bell, .white)
            Self.circle(12, 20.6, 2.2, fill: .white)
        case .gas: Self.fill("M12 1 23 12 12 23 1 12zM10.7 6h2.6v7.5h-2.6zM10.7 15.2h2.6v2.6h-2.6z", .white)
        case .water: Self.fill(Self.drop, .white)
        case .wires: Self.fill(Self.bolt, .white)
        case .vehicle:
            Self.fill("M6.5 3.5h11L20 10h2v8h-2v3h-4v-3H8v3H4v-3H2v-8h2zM7.7 5.8 6.3 10h11.4l-1.4-4.2zM5 13v2.6h3.5V13zM15.5 13v2.6H19V13z", .white)
        case .rescue:                                      // a ring buoy
            Self.circle(12, 12, 10.5, fill: .white)
            Self.stroke("M4.6 4.6 19.4 19.4M19.4 4.6 4.6 19.4", ground, width: 3)
            Self.circle(12, 12, 4.8, fill: ground, rim: .white, width: 1.6)
        case .other:
            Self.fill("M10 2.5h4l-.8 12.5h-2.4z", .white)
            Self.circle(12, 19.5, 2.4, fill: .white)
        }
    }

    func rigPart(_ part: RigPart) -> UIImage {
        render(CGSize(width: 24, height: 24)) {
            switch part {
            case .arrow: Self.fill("M12 2 21 22 12 17.5 3 22z", .white)
            case .truck:
                Self.fill("M1 6.5h13.5v10H1zM15.5 9h4.3L23 12.6v3.9h-7.5z", .white)
                for x in [6.0, 18] { Self.circle(x, 18, 2.6, fill: .white) }
            case .chiefCar, .privateCar:
                Self.fill("M1.5 17v-4.5l3-1.2L8 7h8l3.5 4.3 3 1.2V17z", .white)
                for x in [6.5, 17.5] { Self.circle(x, 17.5, 2.6, fill: .white) }
                // (the beacon is what tells a chief's car from anyone's)
                if part == .chiefCar { Self.fill("M9 5.8V3.6C9 2.7 9.7 2 10.6 2h2.8c.9 0 1.6.7 1.6 1.6v2.2z", .white) }
            }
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
            Self.within(CGRect(x: middle - inner / 2, y: middle - inner / 2, width: inner, height: inner)) { Self.fill(Self.hydrantShape, .white) }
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
            Self.within(CGRect(x: 5, y: 5, width: 14, height: 14)) { Self.fill(Self.hydrantShape, .white) }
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

    func firehouse() -> UIImage {
        let ink = isNight ? UIColor.white : slate
        return render(CGSize(width: 36, height: 36)) {
            let tile = UIBezierPath(roundedRect: CGRect(x: 1.25, y: 1.25, width: 33.5, height: 33.5), cornerRadius: 11)
            Self.rgb(isNight ? 0x2B313A : 0xFFFFFF).setFill()
            tile.fill()
            ink.setStroke()
            tile.lineWidth = 2.5
            tile.stroke()
            Self.within(CGRect(x: 6.5, y: 6, width: 23, height: 23)) { Self.fill(Self.house, ink) }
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

    func site(_ kind: PreplanKind) {
        let white = UIColor.white
        let line = { (path: String) in Self.stroke(path, white, width: 2.4) }
        switch kind {
        case .knoxBox:                                     // a key
            Self.stroke("M11 12c0 2.2-1.8 4-4 4s-4-1.8-4-4 1.8-4 4-4 4 1.8 4 4z", white, width: 2.4)
            line("M11 12h11M17.5 12v4.5M21.5 12v3.5")
        case .fdc:                                         // two inlets into one
            line("M6.5 6.5 12 13l5.5-6.5M12 13v8.5")
            for x in [6.0, 18] { Self.circle(x, 5.5, 3, fill: white) }
        case .standpipeRiser:                              // a riser with an outlet each side
            Self.fill("M10 2h4v20h-4z", white)
            Self.fill("M14 6.5h5v2.6h-5zM5 14.5h5v2.6H5z", white)
            Self.circle(20, 7.8, 2.4, fill: white)
            Self.circle(4, 15.8, 2.4, fill: white)
        case .sprinklerValve:                              // a valve: the bow tie, its stem and wheel
            Self.fill("M3 10v11l9-5.5zM21 10v11l-9-5.5z", white)
            line("M12 15.5V5M7 4.5h10")
        case .alarmPanel:
            Self.fill(Self.bell, white)
            Self.circle(12, 20.6, 2.2, fill: white)
        case .gasShutoff: Self.fill(Self.flame, white)
        case .electricShutoff: Self.fill(Self.bolt, white)
        case .waterShutoff: Self.fill(Self.drop, white)
        case .elevator:                                    // a car, up and down
            line("M5 3h14v18H5z")
            Self.fill("M12 5.5 15.8 10.5H8.2zM12 18.5 8.2 13.5h7.6z", white)
        case .roofAccess: line("M7 2v20M17 2v20M7 6h10M7 12h10M7 18h10")
        case .gateAccess: line("M4 6v16M20 6v16M4 10h16M4 18h16M4 18 20 10")      // posts, rails and a brace
        case .hazmatStorage:                               // the 704 diamond
            line("M12 2 22 12 12 22 2 12z")
            Self.stroke("M7 7l10 10M17 7 7 17", white, width: 1.6)
        case .solarDisconnect:                             // the sun
            Self.circle(12, 12, 4.6, fill: white)
            line("M12 1.5v3.5M12 19v3.5M1.5 12H5M19 12h3.5M4.6 4.6 7 7M17 17l2.4 2.4M19.4 4.6 17 7M7 17l-2.4 2.4")
        case .other:                                       // a ringed dot
            Self.stroke("M20 12c0 4.4-3.6 8-8 8s-8-3.6-8-8 3.6-8 8-8 8 3.6 8 8z", white, width: 2.4)
            Self.circle(12, 12, 3, fill: white)
        }
    }

    func road(_ kind: MapLayers.Kind, _ label: String) -> UIImage {
        let green = Self.rgb(0x12603A), grey = Self.rgb(0x3F4652), yellow = Self.rgb(0xFAD640)
        let (words, fill, ink, rim): (String, UIColor, UIColor, UIColor) = switch kind {
        case .exit: (String(localized: "Exit \(label)"), green, .white, .white)
        case .highwayMilepost: (String(localized: "MP \(label)"), .white, green, green)
        case .railMilepost: (String(localized: "MP \(label)"), .white, Self.ink, grey)
        case .track: (label, grey, .white, .white)
        case .pole: (label, yellow, Self.ink, grey)
        }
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
