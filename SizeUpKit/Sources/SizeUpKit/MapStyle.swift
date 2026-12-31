import Foundation

/// The map's colours, "#RRGGBB": a look of the streets is these values and nothing else.
public struct MapPalette: Hashable, Sendable {
    public var ground, road, casing, mainRoad, words, halo, building, buildingEdge, water, green, rail, houseNumber: String
}

/// The quiet streets seen from farther out, and the stronger ones of a pre-plan close in. Nothing here is red or
/// strongly coloured: the call, the rigs and the water must be what stands out.
public struct MapLook: Hashable, Sendable {
    public let far, near: MapPalette

    public static let day = MapLook(
        far: MapPalette(ground: "#F1EFEA", road: "#FFFFFF", casing: "#CFCAC0", mainRoad: "#FFFFFF", words: "#23262B", halo: "#FFFFFF",
                        building: "#E0DBD1", buildingEdge: "#CDC7BB", water: "#AFD0E6", green: "#DAE6CD", rail: "#6B6F76", houseNumber: "#77736A"),
        near: MapPalette(ground: "#FFFFFF", road: "#D3D6DB", casing: "#A9AEB6", mainRoad: "#C5C9D0", words: "#000000", halo: "#FFFFFF",
                         building: "#F6F7F8", buildingEdge: "#5E6671", water: "#BBDDF5", green: "#FFFFFF", rail: "#1B1E22", houseNumber: "#23262B"))

    public static let night = MapLook(
        far: MapPalette(ground: "#15171B", road: "#3B414B", casing: "#15171B", mainRoad: "#565D69", words: "#F0F2F5", halo: "#15171B",
                        building: "#23272E", buildingEdge: "#30353E", water: "#17324A", green: "#1A2420", rail: "#8A919C", houseNumber: "#8F96A1"),
        near: MapPalette(ground: "#000000", road: "#4A4F57", casing: "#000000", mainRoad: "#4A4F57", words: "#FFFFFF", halo: "#000000",
                         building: "#15181C", buildingEdge: "#98A0AC", water: "#0B2B45", green: "#000000", rail: "#D0D4DA", houseNumber: "#D6DAE0"))

    /// The zooms over which the one becomes the other.
    public static let change = (from: 15.8, to: 16.4)
}

/// Where the streets come from: one value, and nothing else depends on which. Vector tiles in OpenMapTiles' layers,
/// to zoom 14; closer in is drawn from those.
public struct MapBase: Hashable, Sendable {
    /// A TileJSON address, or a PMTiles file.
    public let url: String

    public static let internet = MapBase(url: "https://tiles.openfreemap.org/planet")
    /// A file on the phone, read with no signal.
    public static func file(_ file: URL) -> MapBase { MapBase(url: "pmtiles://" + file.absoluteString) }
}

/// The app's own style: streets, names, buildings and their house numbers, water and rail. No shops or other points of
/// interest, and nothing in three dimensions.
public enum MapStyle {
    /// Said on the map itself, not only behind a button.
    public static let credit = "© OpenMapTiles © OpenStreetMap contributors"
    /// The layer of the tiles the app looks in for the call's building.
    public static let buildings = "building"
    /// The style's source of the streets.
    public static let source = "base"
    /// What the app draws of its own on the ground goes under this layer, so that street names stay on top.
    public static let firstWords = "house-number"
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
        let (from, to) = MapLook.change
        /// The far value becoming the near one.
        func blend(_ far: Any, _ near: Any) -> Any { ["interpolate", ["linear"], ["zoom"], from, far, to, near] as [Any] }
        func color(_ path: KeyPath<MapPalette, String>) -> Any { blend(look.far[keyPath: path], look.near[keyPath: path]) }
        /// A road's width at zooms 13, 16 and 18; a quarter more close in.
        func width(_ a: Double, _ b: Double, _ c: Double) -> [Any] {
            func far(_ z: Double) -> Double {
                let z0 = z < 16 ? 13.0 : 16.0, z1 = z < 16 ? 16.0 : 18.0, v0 = z < 16 ? a : b, v1 = z < 16 ? b : c
                return v0 + (v1 - v0) * (pow(1.6, z - z0) - 1) / (pow(1.6, z1 - z0) - 1)
            }
            return ["interpolate", ["exponential", 1.6], ["zoom"], 13, a, from, far(from), to, far(to) * 1.25, 18, c * 1.25]
        }
        func layer(_ id: String, _ type: String, _ of: String, paint: [String: Any], layout: [String: Any] = [:],
                   filter: [Any]? = nil, zoom: Double? = nil) -> [String: Any] {
            var layer: [String: Any] = ["id": id, "type": type, "source": source, "source-layer": of, "paint": paint, "layout": layout]
            if let filter { layer["filter"] = filter }
            if let zoom { layer["minzoom"] = zoom }
            return layer
        }
        func classes(_ names: [String]) -> [Any] { ["match", ["get", "class"], names, true, false] }
        func words(_ id: String, _ of: String, field: Any, font: Any, size: Any, halo: Double, color path: KeyPath<MapPalette, String> = \.words,
                   layout: [String: Any] = [:], filter: [Any]? = nil, zoom: Double? = nil) -> [String: Any] {
            layer(id, "symbol", of, paint: ["text-color": color(path), "text-halo-color": color(\.halo), "text-halo-width": halo],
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
            layers.append(layer("green", "fill", "landcover", paint: ["fill-color": color(\.green)], filter: classes(["grass", "wood"])))
            layers.append(layer("park", "fill", "park", paint: ["fill-color": color(\.green)]))
            layers.append(layer("water", "fill", "water", paint: ["fill-color": color(\.water)]))
            layers.append(layer("stream", "line", "waterway", paint: ["line-color": color(\.water), "line-width": 2]))
            layers.append(layer("road-casing", "line", "transportation", paint: ["line-color": color(\.casing), "line-width": width(2.5, 9, 25)],
                                layout: round, filter: streets))
            layers.append(layer("road", "line", "transportation", paint: ["line-color": color(\.road), "line-width": width(1.5, 7, 22)],
                                layout: round, filter: streets))
            layers.append(layer("main-road", "line", "transportation", paint: ["line-color": color(\.mainRoad), "line-width": width(3, 10, 28)],
                                layout: round, filter: main))
            layers.append(layer("building", "fill", buildings,
                                paint: ["fill-color": color(\.building), "fill-outline-color": color(\.buildingEdge)], zoom: 14.5))
            layers.append(layer("building-line", "line", buildings,
                                paint: ["line-color": look.near.buildingEdge, "line-width": 1.4, "line-opacity": blend(0, 1)], zoom: from))
        }
        let rail = classes(["rail"])
        layers.append(layer("rail", "line", "transportation", paint: ["line-color": color(\.rail), "line-width": 2], filter: rail))
        layers.append(layer("rail-ties", "line", "transportation",
                            paint: ["line-color": color(\.rail), "line-width": 8, "line-dasharray": [0.25, 1.6]], filter: rail))
        layers.append(words(firstWords, "housenumber", field: ["get", "housenumber"],
                            font: ["step", ["zoom"], ["literal", [font]], 16.1, ["literal", [bold]]], size: blend(11.5, 13),
                            halo: 1.3, color: \.houseNumber, layout: ["text-padding": 6], zoom: 16.6))
        layers.append(words("street-name", "transportation_name", field: name, font: [bold],
                            size: ["interpolate", ["linear"], ["zoom"], 14, 13, from, 14.8, to, 16, 17, 17], halo: 2.4,
                            layout: ["symbol-placement": "line", "symbol-spacing": 260], filter: ["has", "name"], zoom: 13))
        layers.append(words("water-name", "water_name", field: name, font: [font], size: 12, halo: 1.5))
        var town = words("town-name", "place", field: name, font: [bold], size: 15, halo: 1.8,
                         filter: classes(["city", "town", "village", "suburb", "neighbourhood"]))
        town["maxzoom"] = 15
        layers.append(town)
        return layers
    }
}
