import Foundation

/// The map's colours, "#RRGGBB".
public struct MapPalette: Hashable, Sendable, Decodable {
    public let ground, road, casing, mainRoad, words, halo, building, buildingEdge, water, green, rail, houseNumber: String
    /// Where a palette tells these apart, as the website's night map does; else each is as the one beside it.
    public let service, tertiary, motorway, mainWords, townWords, waterWords, waterLine, wood: String?
    public let greenOpacity, parkOpacity: Double?
}

/// The quiet streets seen from farther out, and the stronger ones of a pre-plan close in.
public struct MapLook: Hashable, Sendable, Decodable {
    public let far, near: MapPalette

    public static var day: MapLook { MapLookFile.shared.day }
    public static var night: MapLook { MapLookFile.shared.night }
}

/// Resources/map-look.json: everything about the map's look that isn't tied to Swift, so that the website can read it too
/// (docs/map-look.md).
public struct MapLookFile: Sendable, Decodable {
    /// The zooms over which the far look becomes the near one.
    public struct Change: Sendable, Decodable { public let from, to: Double }
    public struct Colors: Sendable, Decodable { public let call, hose, closure, side, amber, warn, poleTag, poleInk: String }
    public struct Widths: Sendable, Decodable {
        public let roadCasing, road, mainRoad, hose, hoseRim, callBuildingLine, pinScale, rail, railDash: [Double]
        public let nearFactor, outlineLine, stream, closureRim, closureFull, closurePart: Double
    }
    public struct Text: Sendable, Decodable {
        public let houseNumber, street: [Double]
        public let water, town: Double
    }
    public struct Zooms: Sendable, Decodable {
        public let buildings, buildingsFull, streetNames, houseNumbers, townNamesUpTo, sitePoints, callPoints, hose, pinGrows, pinGrown, hydrantClass, sides, exits, mileposts, tenths, poles, tracks, detail: Double
    }

    /// Whether the rigs in quarters are drawn only for the firehouse that was tapped, or for every one.
    public enum RigsInQuarters: String, Sendable, Decodable { case onTap, always }

    public let rigsInQuarters: RigsInQuarters
    public let change: Change
    public let day, night: MapLook
    public let colors: Colors
    public let widths: Widths
    public let callBuildingOpacity: [Double]
    public let text: Text
    public let zooms: Zooms

    // (the app's own file, and a test reads it: nothing to fall back to)
    public static let shared: MapLookFile = {
        let file = Bundle.module.url(forResource: "map-look", withExtension: "json")!
        return try! JSONDecoder().decode(MapLookFile.self, from: Data(contentsOf: file))
    }()
}

/// Where the streets come from: one value, and nothing else depends on which. Vector tiles in OpenMapTiles' layers,
/// to zoom 14; closer in is drawn from those.
public struct MapBase: Hashable, Sendable {
    /// A TileJSON address, or a PMTiles file.
    public let url: String

    public static let internet = MapBase(url: "https://tiles.openfreemap.org/planet")
    /// A file on the phone, read with no signal.
    public static func file(_ file: URL) -> MapBase { MapBase(url: "pmtiles://" + file.absoluteString) }
    /// The file it is read from; nil when it comes from the internet.
    public var file: URL? { url.hasPrefix("pmtiles://") ? URL(string: String(url.dropFirst(10))) : nil }
}

/// The app's own style: streets, names, buildings, water and rail. No shops or other points of
/// interest, and nothing in three dimensions.
public enum MapStyle {
    /// Said on the map itself, not only behind a button.
    public static let credit = "© OpenMapTiles © OpenStreetMap contributors"
    /// The layer of the tiles the app looks in for the call's building.
    public static let buildings = "building"
    /// The style's source of the streets.
    public static let source = "base"
    /// What the app draws of its own on the ground goes under this layer, so that street names stay on top.
    public static let firstWords = "street-name"
    static let font = "Noto Sans Regular", bold = "Noto Sans Bold"
    /// Where aerial photos would come from. Their source and its terms are not settled: nothing shows them yet.
    public static let aerial: String? = nil

    /// The letters shipped with the app, so that names draw with no signal (SIL Open Font License, see MapFonts/OFL.txt).
    public static var builtInGlyphs: String {
        let fonts = Bundle.module.url(forResource: "MapFonts", withExtension: nil)?.absoluteString ?? ""
        return fonts + (fonts.hasSuffix("/") ? "" : "/") + "{fontstack}/{range}.pbf"
    }

    public static func json(_ look: MapLook, base: MapBase = .internet, glyphs: String = builtInGlyphs, aerial: String? = nil) -> Data {
        var sources: [String: Any] = [source: ["type": "vector", "url": base.url]]
        if let aerial { sources["aerial"] = ["type": "raster", "tiles": [aerial], "tileSize": 256] }
        let style: [String: Any] = ["version": 8, "glyphs": glyphs, "sources": sources, "layers": layers(look, aerial: aerial != nil)]
        return (try? JSONSerialization.data(withJSONObject: style, options: .sortedKeys)) ?? Data()
    }

    private static func layers(_ look: MapLook, aerial: Bool) -> [[String: Any]] {
        let file = MapLookFile.shared, widths = file.widths, sizes = file.text, zooms = file.zooms
        let from = file.change.from, to = file.change.to
        /// The far value becoming the near one.
        func blend(_ far: Any, _ near: Any) -> Any { ["interpolate", ["linear"], ["zoom"], from, far, to, near] as [Any] }
        func color(_ path: KeyPath<MapPalette, String>) -> Any { blend(look.far[keyPath: path], look.near[keyPath: path]) }
        /// A road's width at zooms 13, 16 and 18; a quarter more close in.
        func width(_ at: [Double]) -> [Any] {
            let a = at[0], b = at[1], c = at[2]
            func far(_ z: Double) -> Double {
                let z0 = z < 16 ? 13.0 : 16.0, z1 = z < 16 ? 16.0 : 18.0, v0 = z < 16 ? a : b, v1 = z < 16 ? b : c
                return v0 + (v1 - v0) * (pow(1.6, z - z0) - 1) / (pow(1.6, z1 - z0) - 1)
            }
            return ["interpolate", ["exponential", 1.6], ["zoom"], 13, a, from, far(from), to, far(to) * widths.nearFactor, 18, c * widths.nearFactor]
        }
        func layer(_ id: String, _ type: String, _ of: String, paint: [String: Any], layout: [String: Any] = [:],
                   filter: [Any]? = nil, zoom: Double? = nil) -> [String: Any] {
            var layer: [String: Any] = ["id": id, "type": type, "source": source, "source-layer": of, "paint": paint, "layout": layout]
            if let filter { layer["filter"] = filter }
            if let zoom { layer["minzoom"] = zoom }
            return layer
        }
        /// `other`, but for the classes a palette colours apart.
        func byClass(_ other: KeyPath<MapPalette, String>, _ apart: [([String], KeyPath<MapPalette, String?>)]) -> Any {
            func one(_ palette: MapPalette) -> Any {
                let cases = apart.flatMap { names, path -> [Any] in palette[keyPath: path].map { [names, $0] } ?? [] }
                return cases.isEmpty ? palette[keyPath: other] : ["match", ["get", "class"]] as [Any] + cases + [palette[keyPath: other]]
            }
            return blend(one(look.far), one(look.near))
        }
        let big = ["secondary", "primary", "trunk", "motorway"]
        func classes(_ names: [String]) -> [Any] { ["match", ["get", "class"], names, true, false] }
        func words(_ id: String, _ of: String, field: Any, font: Any, size: Any, halo: Double, color paint: Any? = nil,
                   layout: [String: Any] = [:], filter: [Any]? = nil, zoom: Double? = nil) -> [String: Any] {
            layer(id, "symbol", of, paint: ["text-color": paint ?? color(\.words), "text-halo-color": color(\.halo), "text-halo-width": halo],
                  layout: ["text-field": field, "text-font": font, "text-size": size].merging(layout) { $1 }, filter: filter, zoom: zoom)
        }
        let round = ["line-cap": "round", "line-join": "round"]
        let streets = classes(["minor", "service", "tertiary", "secondary", "primary", "trunk", "motorway"])
        let main = classes(["secondary", "primary", "trunk", "motorway"])
        let name: [Any] = ["coalesce", ["get", "name_en"], ["get", "name"]]
        var layers: [[String: Any]] = [["id": "land", "type": "background", "paint": ["background-color": color(\.ground)]]]
        if aerial {
            layers.append(["id": "aerial", "type": "raster", "source": "aerial", "paint": ["raster-saturation": -0.35]])
        } else {
            layers.append(layer("green", "fill", "landcover",
                                paint: ["fill-color": byClass(\.green, [(["wood"], \.wood)]), "fill-opacity": look.near.greenOpacity ?? 1],
                                filter: classes(["grass", "wood"])))
            layers.append(layer("park", "fill", "park", paint: ["fill-color": color(\.green), "fill-opacity": look.near.parkOpacity ?? 1]))
            layers.append(layer("water", "fill", "water", paint: ["fill-color": color(\.water)]))
            layers.append(layer("stream", "line", "waterway", paint: ["line-color": blend(look.far.waterLine ?? look.far.water, look.near.waterLine ?? look.near.water), "line-width": widths.stream]))
            layers.append(layer("road-casing", "line", "transportation", paint: ["line-color": color(\.casing), "line-width": width(widths.roadCasing)],
                                layout: round, filter: streets))
            layers.append(layer("road", "line", "transportation", paint: ["line-color": byClass(\.road, [(["service"], \.service), (["tertiary"], \.tertiary)]), "line-width": width(widths.road)],
                                layout: round, filter: streets))
            layers.append(layer("main-road", "line", "transportation", paint: ["line-color": byClass(\.mainRoad, [(["motorway"], \.motorway)]), "line-width": width(widths.mainRoad)],
                                layout: round, filter: main))
            layers.append(layer("building", "fill", buildings,
                                paint: ["fill-color": color(\.building), "fill-outline-color": color(\.buildingEdge),
                                        "fill-opacity": ["interpolate", ["linear"], ["zoom"], zooms.buildings, 0, zooms.buildingsFull, 1] as [Any]],
                                zoom: zooms.buildings))
        }
        // (one thin dashed line, as on the website)
        layers.append(layer("rail", "line", "transportation",
                            paint: ["line-color": color(\.rail), "line-dasharray": widths.railDash,
                                    "line-width": ["interpolate", ["linear"], ["zoom"], 11, widths.rail[0], 17, widths.rail[1]] as [Any]],
                            filter: ["all", classes(["rail", "transit"]), ["!=", ["get", "brunnel"], "tunnel"]]))
        layers.append(words(firstWords, "transportation_name", field: name, font: [bold],
                            size: ["interpolate", ["linear"], ["zoom"], 14, sizes.street[0], from, sizes.street[1], to, sizes.street[2], 17, sizes.street[3]], halo: 2.4,
                            color: byClass(\.words, [(big, \.mainWords)]),
                            layout: ["symbol-placement": "line", "symbol-spacing": 260], filter: ["has", "name"], zoom: zooms.streetNames))
        layers.append(words("water-name", "water_name", field: name, font: [font], size: sizes.water, halo: 1.5,
                            color: blend(look.far.waterWords ?? look.far.words, look.near.waterWords ?? look.near.words)))
        var town = words("town-name", "place", field: name, font: [bold], size: sizes.town, halo: 1.8,
                         color: blend(look.far.townWords ?? look.far.words, look.near.townWords ?? look.near.words),
                         filter: classes(["city", "town", "village", "suburb", "neighbourhood"]))
        town["maxzoom"] = zooms.townNamesUpTo
        layers.append(town)
        return layers
    }
}
