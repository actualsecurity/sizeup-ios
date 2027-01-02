import SizeUpKit
import UIKit

/// A rig seen from above, as the website draws it, turned to its heading, its number on the roof.
enum MapVehicle {
    enum State: String, CaseIterable { case responding, idle, onScene, outOfService, stale, estimated }

    /// Nose to tail and across, in points, when an engine is `length` long (`VehicleScale`).
    static func size(_ kind: VehicleKind, length: CGFloat) -> CGSize {
        let size = VehicleScale.shared.size(kind, engine: Double(length))
        return CGSize(width: size.width, height: size.length)
    }

    /// The `length` to pass: one at every zoom, and the real one once the map's scale is bigger (105 at most).
    static func engineLength(metersPerPoint: Double?) -> CGFloat {
        CGFloat(min(105, VehicleScale.shared.engineLength(metersPerPoint: metersPerPoint)))
    }

    /// Centred on the vehicle's middle, its nose up: the map turns it. `length` is an engine's, nose to tail in points.
    /// With a `code` that fits, it is on the roof (`showsNumber`), read from tail to nose; `isOver` turns it end for end,
    /// for a rig heading where that would be upside down. Safe off the main thread.
    static func image(_ kind: VehicleKind, _ state: State, code: String? = nil, length: CGFloat, isDark: Bool, isSmall: Bool = false,
                      isOver: Bool = false) -> UIImage {
        draw(kind, state, code: code, length: length, isDark: isDark, isSmall: isSmall, isOver: isOver)
    }

    /// False: no room for it at 12 points or more, so it goes in a label beside the rig.
    static func showsNumber(_ code: String, _ kind: VehicleKind, length: CGFloat) -> Bool {
        fontSize(code, kind, length: length) != nil
    }

    /// The clear stretch of roof behind the cab and light bar, as parts of the length from the nose.
    static func roof(_ kind: VehicleKind) -> ClosedRange<Double> {
        switch kind {
        case .engine: 0.14...0.97
        case .ladder: 0.23...0.95
        case .tower: 0.22...0.96
        case .rescue: 0.13...0.96
        // (a car is mostly cab: the number goes from the light bar back, to fit at all)
        case .suv: 0.11...0.99
        case .arff: 0.18...0.97
        case .other: 0.11...0.99
        }
    }

    /// A car's roof is short: narrow lettering there, so that a number of four digits fits at 11 points.
    private static func font(_ size: CGFloat, _ kind: VehicleKind) -> UIFont {
        .systemFont(ofSize: size, weight: .bold, width: kind == .suv || kind == .other ? .condensed : .standard)
    }

    private static func fontSize(_ code: String, _ kind: VehicleKind, length: CGFloat) -> CGFloat? {
        let range = roof(kind), room = CGFloat(range.upperBound - range.lowerBound) * size(kind, length: length).height
        let least = kind == .suv || kind == .other ? 11 : 12
        return stride(from: 15, through: least, by: -1).map { CGFloat($0) }.first { (code as NSString).size(withAttributes: [.font: font($0, kind)]).width + 2 <= room }
    }

    private static func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func draw(_ kind: VehicleKind, _ state: State, code: String?, length engine: CGFloat, isDark: Bool, isSmall: Bool,
                             isOver: Bool) -> UIImage {
        let shape = VehicleShape.of(kind), drawn = size(kind, length: engine)
        let width = drawn.width, length = drawn.height
        let picture = CGSize(width: width + 10, height: length + 10)
        let slate = rgb(isDark ? 0x3A4453 : 0x1F2937)
        let status: UIColor = switch state {
        case .responding: rgb(0xE8101C)
        case .onScene: rgb(0xB84A30)
        case .outOfService: rgb(0xA9AEB6)
        case .idle, .stale, .estimated: slate
        }
        let layers = shape.layers
        let scale = CGAffineTransform(scaleX: width / CGFloat(shape.width * 10), y: length / CGFloat(shape.length * 10))
        func outline(_ data: String) -> UIBezierPath {
            let path = bezier(data)
            path.apply(scale)
            return path
        }

        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 3
        return UIGraphicsImageRenderer(size: picture, format: format).image { renderer in
            let context = renderer.cgContext
            context.translateBy(x: (picture.width - width) / 2, y: (picture.height - length) / 2)
            // (one out of service is drawn through: pale beside those in service, by day and night; its number is not)
            context.saveGState()
            if state == .outOfService { context.setAlpha(0.5) }
            context.beginTransparencyLayer(auxiliaryInfo: nil)

            // The white edge, outside the body, with a little shade so that it shows on a pale map.
            let bodies = layers.filter { $0.style == "b" }.map { outline($0.path) }
            context.saveGState()
            context.setShadow(offset: .zero, blur: 2.5, color: UIColor.black.withAlphaComponent(0.75).cgColor)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            for body in bodies {
                body.lineJoinStyle = .round
                // (drawn smaller by the map far out: heavier there, so that the edge is still 1.5 points on the screen when responding)
                body.lineWidth = state == .responding ? (isSmall ? 10 : 5) : (isSmall ? 5 : 2.5)
                if state == .estimated {
                    (body.lineWidth, body.lineCapStyle) = (3, .round)
                    body.setLineDash([0.5, 4.5], count: 2, phase: 0)
                }
                UIColor.white.setStroke()
                body.stroke()
            }
            context.endTransparencyLayer()
            context.restoreGState()

            let faint: CGFloat = switch state {
            case .stale: 0.25
            case .estimated, .outOfService: 0.45
            default: 1
            }
            for layer in layers {
                let path = outline(layer.path)
                var fill: UIColor?, line: UIColor?, weight: CGFloat = 0.5
                let dark = rgb(0x080A0C, 0.75)
                switch layer.style {
                case "b":
                    fill = switch state {
                    case .stale: rgb(isDark ? 0x111315 : 0xF4F5F7)          // hollow
                    case .estimated: rgb(isDark ? 0x111315 : 0xF4F5F7).mixed(with: status, 0.55)
                    default: status
                    }
                    // (a hollow or a guessed one says its status on its edge)
                    if state == .stale { (line, weight) = (isDark ? rgb(0x9AA3AD) : status, 2) }
                case "g": fill = rgb(0x142030)
                case "lt": fill = rgb(0xF4F6F8)
                case "rd": fill = rgb(0xFF3B30)
                case "d": fill = rgb(0x000000, 0.32)
                case "p": fill = rgb(0xFFFFFF, 0.2)
                case "h": fill = rgb(0xF0E8D4, 0.75)
                case "m": (fill, line) = (rgb(0xD5DBE2), dark)
                case "bk": (fill, line) = (rgb(0xF2F4F7), dark)
                case "mi": fill = rgb(0xAEB6C0)
                case "mf": fill = rgb(0xD5DBE2, 0.4)
                case "k": (fill, line) = (rgb(0x59616B), dark)
                case "ln": (line, weight) = (rgb(0x000000, 0.35), 0.6)
                case "rg": (line, weight) = (rgb(0xD5DBE2), 0.8)
                default: break
                }
                let alpha = layer.style == "b" ? 1 : faint
                context.saveGState()
                context.setAlpha(alpha)
                if let fill {
                    fill.setFill()
                    path.fill()
                }
                if let line {
                    line.setStroke()
                    path.lineWidth = weight
                    path.stroke()
                }
                context.restoreGState()
            }

            context.endTransparencyLayer()
            context.restoreGState()

            guard let code, !code.isEmpty, let size = fontSize(code, kind, length: engine) else { return }
            var attributes: [NSAttributedString.Key: Any] = [.font: font(size, kind), .foregroundColor: UIColor.white]
            // (struck through, as on the website)
            if state == .outOfService { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let words = (code as NSString).size(withAttributes: attributes), range = roof(kind)
            let long = min(words.width + 4, CGFloat(range.upperBound - range.lowerBound) * length)
            let across = ceil(font(size, kind).capHeight) + 2.5
            context.translateBy(x: width / 2, y: CGFloat(range.lowerBound + range.upperBound) / 2 * length)
            // Along the rig, reading from tail to nose; turned end for end where that would be upside down.
            context.rotate(by: isOver ? .pi / 2 : -.pi / 2)
            // The plate is the status's own colour, a shade darker; a hollow or guessed rig's is plain dark.
            let plate = UIBezierPath(roundedRect: CGRect(x: -long / 2, y: -across / 2, width: long, height: across), cornerRadius: 2.5)
            (state == .stale || state == .estimated ? rgb(0x111318) : status.mixed(with: .black, state == .outOfService ? 0.6 : 0.18)).setFill()
            plate.fill()
            (code as NSString).draw(at: CGPoint(x: -words.width / 2, y: -words.height / 2), withAttributes: attributes)
        }
    }

    /// The brought-over paths: M, L, C and Z, absolute, numbers parted by a space.
    private static func bezier(_ data: String) -> UIBezierPath {
        let path = UIBezierPath()
        for part in data.matches(of: /([MLCZ])([^MLCZ]*)/) {
            let v = part.output.2.split(separator: " ").compactMap { Double($0) }.map { CGFloat($0) }
            switch part.output.1 {
            case "M" where v.count == 2: path.move(to: CGPoint(x: v[0], y: v[1]))
            case "L" where v.count == 2: path.addLine(to: CGPoint(x: v[0], y: v[1]))
            case "C" where v.count == 6:
                path.addCurve(to: CGPoint(x: v[4], y: v[5]), controlPoint1: CGPoint(x: v[0], y: v[1]), controlPoint2: CGPoint(x: v[2], y: v[3]))
            case "Z": path.close()
            default: break
            }
        }
        return path
    }
}

private extension UIColor {
    func mixed(with other: UIColor, _ part: CGFloat) -> UIColor {
        var a: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0), b = a
        getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
        other.getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
        return UIColor(red: a.0 + (b.0 - a.0) * part, green: a.1 + (b.1 - a.1) * part, blue: a.2 + (b.2 - a.2) * part, alpha: 1)
    }
}
