import SizeUpKit
import SwiftUI

/// Everything a mark can look like: the signs of `MapIcons`, with what is written on and under them. Each is drawn once
/// for each theme, however many marks share it.
enum MarkLook: Hashable {
    enum RigState: Hashable { case run, other, stale(minutes: Int), estimated, outOfService }

    case call(MapCallKind, isQuiet: Bool, side: PinSide = .above)
    /// A rig seen from above (`MapVehicle`), its code on the roof when given.
    case vehicle(VehicleKind, MapVehicle.State, code: String?, length: Int, isSmall: Bool, isOver: Bool)
    /// A small label beside a rig: how old its place is, and its code where the roof has no room for it.
    case rigTag(String, isSmall: Bool, isStruck: Bool = false)
    /// How many marks lie where one is shown.
    case count(Int)
    /// Close in; the nearest with its hose length under it.
    case hydrant(HydrantSign)
    /// Farther out: one light blue, whatever its class.
    case hydrantFar(isOut: Bool, isRestricted: Bool = false)
    /// Farther out: with how many rigs are in it on a chip (0: none written), and beside it the codes of those sent that
    /// haven't left.
    case firehouse(count: Int, isPicked: Bool = false, away: String = "")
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

    /// One store of pictures for every map, with an end to it.
    @MainActor private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        return cache
    }()

    private func key(_ isDark: Bool) -> NSString { "\(self)/\(isDark)" as NSString }

    @MainActor func image(isDark: Bool) -> UIImage {
        if let image = Self.cache.object(forKey: key(isDark)) { return image }
        let image = vehiclePicture(isDark: isDark) ?? make(isDark ? .night : .day, isDark: isDark)
        keep(image, isDark: isDark)
        return image
    }

    @MainActor func isReady(isDark: Bool) -> Bool { Self.cache.object(forKey: key(isDark)) != nil }
    @MainActor func keep(_ image: UIImage, isDark: Bool) { Self.cache.setObject(image, forKey: key(isDark)) }

    /// A rig's picture, which can be drawn off the main thread; nil for any other look.
    func vehiclePicture(isDark: Bool) -> UIImage? {
        guard case .vehicle(let kind, let state, let code, let length, let isSmall, let isOver) = self else { return nil }
        return MapVehicle.image(kind, state, code: code, length: CGFloat(length), isDark: isDark, isSmall: isSmall, isOver: isOver)
    }

    @MainActor private func make(_ theme: MapTheme, isDark: Bool) -> UIImage {
        let ink: UIColor = isDark ? .white : UIColor(white: 0.08, alpha: 1), halo: UIColor = isDark ? .black : .white
        switch self {
        case .call(let kind, let isQuiet, let side): return MapIcon.call(kind, isQuiet: isQuiet, side: side).image(theme)
        case .vehicle: return vehiclePicture(isDark: isDark) ?? UIImage()
        case .rigTag(let words, let isSmall, let isStruck): return Self.tag(words, isSmall: isSmall, isStruck: isStruck)
        case .count(let count):
            return Self.draw(CGSize(width: 20, height: 20)) {
                let circle = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 18, height: 18))
                UIColor(white: 0.08, alpha: 1).setFill()
                circle.fill()
                UIColor.white.setStroke()
                circle.lineWidth = 1.5
                circle.stroke()
                let words = String(count) as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12, weight: .heavy), .foregroundColor: UIColor.white]
                let size = words.size(withAttributes: attributes)
                words.draw(at: CGPoint(x: 10 - size.width / 2, y: 10 - size.height / 2), withAttributes: attributes)
            }
        case .hydrant(let sign):
            let icon = MapIcon.hydrant(MapHydrant(sign)).image(theme)
            // (the class is on the sign already: under it only the length, and any warning)
            let length = sign.words.split(separator: " ").filter { word in sign.rating.map { word != $0 && word != "\($0)?" } ?? true }.joined(separator: " ")
            // (the least hose the strongest)
            return length.isEmpty ? icon : Self.beside(icon, length, size: sign.isLeast ? 18 : 14, ink: ink, halo: halo)
        case .hydrantFar(let isOut, let isRestricted):
            let icon = MapIcon.hydrantFar(isOut: isOut).image(theme)
            guard isRestricted, !isOut else { return icon }
            // (its warning at every zoom, the sign still in the middle)
            return Self.draw(CGSize(width: icon.size.width + 12, height: icon.size.height + 12)) {
                icon.draw(at: CGPoint(x: 6, y: 6))
                let dot = UIBezierPath(ovalIn: CGRect(x: 0.75, y: icon.size.height - 2, width: 13, height: 13))
                UIColor(hex: "#F5B83D").setFill()
                dot.fill()
                UIColor(white: 0.08, alpha: 1).setStroke()
                dot.lineWidth = 1.5
                dot.stroke()
                ("!" as NSString).draw(at: CGPoint(x: 5.25, y: icon.size.height - 2.5),
                                       withAttributes: [.font: UIFont.systemFont(ofSize: 11, weight: .black), .foregroundColor: UIColor(white: 0.08, alpha: 1)])
            }
        case .firehouse(let count, let isPicked, let away): return Self.firehouse(count: count, isPicked: isPicked, away: away, theme)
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
        guard case .hydrant(let sign) = self, !sign.words.isEmpty else { return 0 }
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
        // (mitred, a stroke sticks out in black wedges from an M or a 2)
        UIGraphicsGetCurrentContext()?.setLineJoin(.round)
        text.draw(at: at, withAttributes: rim)
        var fill = attributes(size)
        fill[.foregroundColor] = ink
        text.draw(at: at, withAttributes: fill)
    }

    /// The website's sign and, on top of it, its chip saying how many are in; a ring round the one picked. The sign
    /// stays in the middle of the picture, on its place.
    private static func firehouse(count: Int, isPicked: Bool, away: String, _ theme: MapTheme) -> UIImage {
        let icon = MapIcon.firehouse.image(theme)
        let sent: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: UIColor.white]
        let written = (away as NSString).size(withAttributes: sent)
        // (as wide on the left as on the right, so that the sign's middle stays the picture's)
        let beside = away.isEmpty ? 0 : written.width + 10
        let size = CGSize(width: 44 + 2 * max(0, beside - 4), height: 48), middle = CGPoint(x: 22 + max(0, beside - 4), y: 24)
        return draw(size) {
            if !away.isEmpty {
                let box = CGRect(x: middle.x - 18 - written.width - 10, y: middle.y - 10, width: written.width + 10, height: 20)
                let plate = UIBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 6)
                UIColor(red: 17 / 255, green: 19 / 255, blue: 21 / 255, alpha: 0.92).setFill()
                plate.fill()
                UIColor(hex: MapLookFile.shared.colors.amber).setStroke()
                plate.stroke()
                (away as NSString).draw(at: CGPoint(x: box.minX + 5, y: box.midY - written.height / 2), withAttributes: sent)
            }
            if isPicked {
                let ring = UIBezierPath(ovalIn: CGRect(x: middle.x - 19, y: middle.y - 19, width: 38, height: 38))
                ring.lineWidth = 6
                UIColor(hex: "#15181B").setStroke()
                ring.stroke()
                ring.lineWidth = 3
                UIColor(hex: MapLookFile.shared.colors.amber).setStroke()
                ring.stroke()
            }
            icon.draw(at: CGPoint(x: middle.x - icon.size.width / 2, y: middle.y - icon.size.height / 2))
            guard count > 0 else { return }
            // (13 points above the sign's middle, as on the website)
            let words = String(count) as NSString
            let letters: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold), .foregroundColor: UIColor.white]
            let text = words.size(withAttributes: letters)
            let box = CGRect(x: middle.x - max(16, text.width + 8) / 2, y: middle.y - 13 - 8, width: max(16, text.width + 8), height: 16)
            let chip = UIBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 8)
            UIColor(red: 17 / 255, green: 19 / 255, blue: 21 / 255, alpha: 0.92).setFill()
            chip.fill()
            UIColor.white.withAlphaComponent(0.85).setStroke()
            chip.stroke()
            words.draw(at: CGPoint(x: box.midX - text.width / 2, y: box.midY - text.height / 2), withAttributes: letters)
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

    /// 14 points close in; farther out 11, in a thin box.
    private static func tag(_ words: String, isSmall: Bool, isStruck: Bool) -> UIImage {
        var letters = attributes(isSmall ? 11 : 14)
        letters[.foregroundColor] = UIColor.white
        if isStruck { letters[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let text = (words as NSString).size(withAttributes: letters)
        let (across, down): (CGFloat, CGFloat) = isSmall ? (3, 1) : (6, 3)
        let size = CGSize(width: ceil(text.width) + 2 * across, height: ceil(text.height) + 2 * down)
        return draw(size) {
            UIColor(red: 21 / 255, green: 24 / 255, blue: 27 / 255, alpha: 0.92).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: isSmall ? 3 : 5).fill()
            (words as NSString).draw(at: CGPoint(x: across, y: down), withAttributes: letters)
        }
    }
}
