import SizeUpKit
import SwiftUI

/// Everything a mark can look like: the signs of `MapIcons`, with what is written on and under them. Each is drawn once
/// for each theme, however many marks share it.
enum MarkLook: Hashable {
    enum RigState: Hashable { case run, other, stale(minutes: Int), estimated }

    case call(MapCallKind, isQuiet: Bool)
    case rig(code: String, state: RigState, heading: Int?)
    /// Close in; the nearest with its hose length under it.
    case hydrant(HydrantSign)
    /// Farther out: one light blue, whatever its class.
    case hydrantFar(isOut: Bool)
    /// With the rigs in quarters under it.
    case firehouse(codes: String)
    case closure
    case person(isStale: Bool)
    case point(PreplanKind, isNearby: Bool)
    case photo(heading: Double?)
    case layer(MapLayers.Kind, label: String)
    case side(String)

    static func rig(_ names: [String], _ state: RigState, heading: Double?) -> MarkLook {
        let code = names.count > 3 ? "\(names[0]) +\(names.count - 1)" : names.joined(separator: " ")
        // (to 15 degrees: a drawing for each degree would be a lot of drawings)
        return .rig(code: code, state: state, heading: heading.map { Int(($0 / 15).rounded()) * 15 % 360 })
    }

    @MainActor private static var drawn: [Drawn: UIImage] = [:]

    private struct Drawn: Hashable {
        let look: MarkLook
        let isDark: Bool
    }

    @MainActor func image(isDark: Bool) -> UIImage {
        let key = Drawn(look: self, isDark: isDark)
        if let image = Self.drawn[key] { return image }
        let image = make(isDark ? .night : .day, isDark: isDark)
        Self.drawn[key] = image
        return image
    }

    @MainActor private func make(_ theme: MapTheme, isDark: Bool) -> UIImage {
        let ink: UIColor = isDark ? .white : UIColor(white: 0.08, alpha: 1), halo: UIColor = isDark ? .black : .white
        switch self {
        case .call(let kind, let isQuiet): return MapIcon.call(kind, isQuiet: isQuiet).image(theme)
        case .rig(let code, let state, let heading): return Self.pill(code, state, heading: heading, theme: theme)
        case .hydrant(let sign):
            let icon = MapIcon.hydrant(MapHydrant(sign)).image(theme)
            // (the class is on the sign already: under it only the length, and any warning)
            let length = sign.words.split(separator: " ").filter { word in sign.rating.map { word != $0 && word != "\($0)?" } ?? true }.joined(separator: " ")
            return sign.isLeast ? Self.labelled(icon, length, size: 18, ink: ink, halo: halo) : icon
        case .hydrantFar(let isOut): return MapIcon.hydrantFar(isOut: isOut).image(theme)
        case .firehouse(let codes):
            let icon = MapIcon.firehouse.image(theme)
            return codes.isEmpty ? icon : Self.labelled(icon, codes, size: 15, ink: ink, halo: halo)
        case .closure: return MapIcon.closure.image(theme)
        case .person(let isStale):
            return Self.draw(CGSize(width: 22, height: 22)) {
                let circle = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 20, height: 20))
                UIColor.white.withAlphaComponent(isStale ? 0.45 : 0.85).setFill()
                circle.fill()
                let indigo = UIColor.systemIndigo.withAlphaComponent(isStale ? 0.45 : 0.85)
                indigo.setStroke()
                circle.lineWidth = 2
                circle.stroke()
                let walker = UIImage(systemName: "figure.walk", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))?
                    .withTintColor(indigo)
                if let walker { walker.draw(at: CGPoint(x: 11 - walker.size.width / 2, y: 11 - walker.size.height / 2)) }
            }
        case .point(let kind, let isNearby):
            let icon = MapIcon.site(kind).image(theme)
            return isNearby ? Self.draw(icon.size) { icon.draw(at: .zero, blendMode: .normal, alpha: 0.75) } : icon
        case .photo(let heading):
            let view = PhotoMark(heading: heading)
            return UIGraphicsImageRenderer(bounds: view.bounds).image { view.layer.render(in: $0.cgContext) }
        case .layer(let kind, let label): return MapIcon.road(kind, label: label).image(theme)
        case .side(let letter):
            let red = UIColor(hex: MapLookFile.shared.colors.side)
            return Self.draw(Self.size(of: letter, size: 20)) { Self.write(letter, size: 20, at: .zero, ink: red, halo: halo) }
        }
    }

    private static func draw(_ size: CGSize, _ paint: () -> Void) -> UIImage { UIGraphicsImageRenderer(size: size).image { _ in paint() } }

    private static func attributes(_ size: CGFloat) -> [NSAttributedString.Key: Any] { [.font: UIFont.systemFont(ofSize: size, weight: .heavy)] }

    private static func size(of words: String, size: CGFloat) -> CGSize {
        let text = (words as NSString).size(withAttributes: attributes(size))
        return CGSize(width: ceil(text.width) + 8, height: ceil(text.height) + 4)
    }

    /// Words with a rim around the letters, so that they read over any ground.
    private static func write(_ words: String, size: CGFloat, at point: CGPoint, ink: UIColor, halo: UIColor) {
        let text = words as NSString, at = CGPoint(x: point.x + 4, y: point.y + 2)
        var rim = attributes(size)
        (rim[.strokeColor], rim[.strokeWidth]) = (halo, 28)
        text.draw(at: at, withAttributes: rim)
        var fill = attributes(size)
        fill[.foregroundColor] = ink
        text.draw(at: at, withAttributes: fill)
    }

    /// A sign with words under it, the sign still in the middle of the picture: it is what sits on the place.
    private static func labelled(_ icon: UIImage, _ words: String, size: CGFloat, ink: UIColor, halo: UIColor) -> UIImage {
        let text = Self.size(of: words, size: size)
        let whole = CGSize(width: max(icon.size.width, text.width), height: icon.size.height + 2 * text.height)
        return draw(whole) {
            icon.draw(at: CGPoint(x: (whole.width - icon.size.width) / 2, y: text.height))
            write(words, size: size, at: CGPoint(x: (whole.width - text.width) / 2, y: text.height + icon.size.height), ink: ink, halo: halo)
        }
    }

    /// A rig's pill: an arrow in the direction it drives and its code. Red while it runs, dark otherwise, grey with its
    /// age when old, white and dashed with "est." when only estimated: told apart by words and looks, not colour alone.
    private static func pill(_ code: String, _ state: RigState, heading: Int?, theme: MapTheme) -> UIImage {
        let dark = UIColor(red: 0x1F / 255, green: 0x29 / 255, blue: 0x37 / 255, alpha: 1)
        let (words, fill, ink): (String, UIColor, UIColor) = switch state {
        case .run: (code, UIColor(red: 0xE8 / 255, green: 0x10 / 255, blue: 0x1C / 255, alpha: 1), .white)
        case .other: (code, theme == .day ? dark : UIColor(red: 0x3A / 255, green: 0x44 / 255, blue: 0x53 / 255, alpha: 1), .white)
        case .stale(let minutes): ("\(code) · \(minutes) min", UIColor(red: 0.42, green: 0.45, blue: 0.50, alpha: 1), .white)
        case .estimated: ("\(code) est.", .white, dark)
        }
        let part: RigPart = heading == nil ? .truck : .arrow
        let glyph = MapIcon.rigPart(part).image(theme, side: 20).withTintColor(ink, renderingMode: .alwaysOriginal)
        var attributes = attributes(17)
        attributes[.foregroundColor] = ink
        let text = (words as NSString).size(withAttributes: attributes)
        // (the beacon tells a running rig apart without colour)
        let beacon = state == .run ? UIImage(systemName: "light.beacon.max.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))?
            .withTintColor(ink, renderingMode: .alwaysOriginal) : nil
        let width = 9 + glyph.size.width + 6 + ceil(text.width) + (beacon.map { $0.size.width + 5 } ?? 0) + 11
        return draw(CGSize(width: width + 2, height: 38)) {
            UIGraphicsGetCurrentContext()?.translateBy(x: 1, y: 1)
            let pill = UIBezierPath(roundedRect: CGRect(x: 1.25, y: 1.25, width: width - 2.5, height: 33.5), cornerRadius: 16.75)
            fill.setFill()
            pill.fill()
            (state == .estimated ? dark : .white).setStroke()
            pill.lineWidth = 2.5
            if state == .estimated { pill.setLineDash([4, 3], count: 2, phase: 0) }
            pill.stroke()
            // (by day a thin dark line outside the white, so that it stands off a pale map)
            if theme == .day {
                let outline = UIBezierPath(roundedRect: CGRect(x: -0.5, y: -0.5, width: width + 1, height: 37), cornerRadius: 18.5)
                UIColor(red: 0x11 / 255, green: 0x13 / 255, blue: 0x18 / 255, alpha: 0.7).setStroke()
                outline.lineWidth = 1
                outline.stroke()
            }
            if let context = UIGraphicsGetCurrentContext() {
                context.saveGState()
                context.translateBy(x: 9 + glyph.size.width / 2, y: 18)
                context.rotate(by: CGFloat(heading ?? 0) * .pi / 180)
                glyph.draw(at: CGPoint(x: -glyph.size.width / 2, y: -glyph.size.height / 2))
                context.restoreGState()
            }
            var x = 9 + glyph.size.width + 6
            (words as NSString).draw(at: CGPoint(x: x, y: 18 - text.height / 2), withAttributes: attributes)
            x += ceil(text.width) + 5
            if let beacon { beacon.draw(at: CGPoint(x: x, y: 18 - beacon.size.height / 2)) }
        }
    }
}
