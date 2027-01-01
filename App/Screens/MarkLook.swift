import SizeUpKit
import SwiftUI

/// Everything a mark can look like: the signs of `MapIcons`, with what is written on and under them. Each is drawn once
/// for each theme, however many marks share it.
enum MarkLook: Hashable {
    enum RigState: Hashable { case run, other, stale(minutes: Int), estimated }

    case call(MapCallKind, isQuiet: Bool)
    /// A rig seen from above (`MapVehicle`), its code on the roof when given.
    case vehicle(VehicleKind, MapVehicle.State, code: String?, heading: Int, length: Int, isSmall: Bool)
    /// Its code in a small label beside it: close in, and where the roof has no room for it.
    case rigTag(String, isRun: Bool)
    /// Close in; the nearest with its hose length under it.
    case hydrant(HydrantSign)
    /// Farther out: one light blue, whatever its class.
    case hydrantFar(isOut: Bool)
    /// With the rigs in quarters under it.
    case firehouse(codes: String)
    /// Closed, or (a warning, not a stop) partly closed.
    case closure(isFull: Bool)
    /// A building with site information.
    case siteInfo
    case person(isStale: Bool)
    case point(PreplanKind, isNearby: Bool)
    case photo(heading: Double?)
    case layer(MapLayers.Kind, label: String)
    case side(String)

    static func code(_ names: [String]) -> String { names.count > 3 ? "\(names[0]) +\(names.count - 1)" : names.joined(separator: " ") }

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
        case .vehicle(let kind, let state, let code, let heading, let length, let isSmall):
            return MapVehicle.image(kind, state, code: code, heading: heading, length: CGFloat(length), isDark: isDark, isSmall: isSmall)
        case .rigTag(let words, let isRun): return Self.tag(words, edge: isRun ? UIColor(hex: MapLookFile.shared.colors.call) : UIColor(hex: "#64748B"))
        case .hydrant(let sign):
            let icon = MapIcon.hydrant(MapHydrant(sign)).image(theme)
            // (the class is on the sign already: under it only the length, and any warning)
            let length = sign.words.split(separator: " ").filter { word in sign.rating.map { word != $0 && word != "\($0)?" } ?? true }.joined(separator: " ")
            return sign.isLeast ? Self.beside(icon, length, size: 18, ink: ink, halo: halo) : icon
        case .hydrantFar(let isOut): return MapIcon.hydrantFar(isOut: isOut).image(theme)
        case .firehouse(let codes):
            let icon = MapIcon.firehouse.image(theme)
            return codes.isEmpty ? icon : Self.labelled(icon, codes, size: 15, ink: ink, halo: halo)
        case .closure(let isFull): return isFull ? MapIcon.closure.image(theme) : Self.warning()
        case .siteInfo:
            return Self.draw(CGSize(width: 22, height: 22)) {
                let circle = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 20, height: 20))
                UIColor(hex: isDark ? "#3A4453" : "#1F2937").setFill()
                circle.fill()
                UIColor.white.setStroke()
                circle.lineWidth = 1.5
                circle.stroke()
                let paper = UIImage(systemName: "doc.text.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
                if let paper { paper.draw(at: CGPoint(x: 11 - paper.size.width / 2, y: 11 - paper.size.height / 2)) }
            }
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

    /// How far the picture's middle is from its sign, where words stand to one side of it.
    @MainActor func shift(isDark: Bool) -> CGFloat {
        guard case .hydrant(let sign) = self, sign.isLeast else { return 0 }
        return (image(isDark: isDark).size.width - MapIcon.hydrant(MapHydrant(sign)).image(isDark ? .night : .day).size.width) / 2
    }

    /// A yellow warning triangle with its mark, in a dark rim.
    private static func warning() -> UIImage {
        draw(CGSize(width: 34, height: 31)) {
            let triangle = UIBezierPath()
            triangle.move(to: CGPoint(x: 17, y: 2.5))
            triangle.addLine(to: CGPoint(x: 32, y: 28.5))
            triangle.addLine(to: CGPoint(x: 2, y: 28.5))
            triangle.close()
            triangle.lineJoinStyle = .round
            UIColor.white.setStroke()
            triangle.lineWidth = 5
            triangle.stroke()
            UIColor(hex: "#FFD60A").setFill()
            triangle.fill()
            UIColor(white: 0.08, alpha: 1).setStroke()
            triangle.lineWidth = 2
            triangle.stroke()
            UIColor(white: 0.08, alpha: 1).setFill()
            UIBezierPath(roundedRect: CGRect(x: 15.25, y: 11, width: 3.5, height: 9.5), cornerRadius: 1.75).fill()
            UIBezierPath(ovalIn: CGRect(x: 15, y: 22, width: 4, height: 4)).fill()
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

    /// A sign with words right beside it (the hydrant's class sits on its upper shoulder, so they hang a little low).
    private static func beside(_ icon: UIImage, _ words: String, size: CGFloat, ink: UIColor, halo: UIColor) -> UIImage {
        let text = Self.size(of: words, size: size)
        // (the sign's picture has 10 points of clear room about its disc)
        let left = icon.size.width - 9
        return draw(CGSize(width: left + text.width, height: icon.size.height)) {
            icon.draw(at: .zero)
            write(words, size: size, at: CGPoint(x: left, y: icon.size.height / 2 - 4), ink: ink, halo: halo)
        }
    }

    private static func tag(_ words: String, edge: UIColor) -> UIImage {
        var attributes = attributes(14)
        attributes[.foregroundColor] = UIColor.white
        let text = (words as NSString).size(withAttributes: attributes)
        let size = CGSize(width: ceil(text.width) + 14, height: ceil(text.height) + 6)
        return draw(size) {
            UIColor(red: 21 / 255, green: 24 / 255, blue: 27 / 255, alpha: 0.92).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 5).fill()
            edge.setFill()
            UIRectFill(CGRect(x: 0, y: 3, width: 3, height: size.height - 6))
            (words as NSString).draw(at: CGPoint(x: 8, y: 3), withAttributes: attributes)
        }
    }
}
