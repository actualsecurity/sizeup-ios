import Foundation

/// The map's colours, "#RRGGBB": a look of the streets is these values and nothing else. The names are the website's
/// (map-style.js), so that one table can serve both; `night` is its table.
public struct MapPalette: Hashable, Sendable {
    public var bg, residential, industrial, wood, grass, water, waterLine, building, buildingEdge: String
    /// Around a road, where its colour alone would not stand off the ground.
    public var roadEdge: String
    public var path, service, minor, tertiary, major, motorway, rail: String
    public var roadLabel, majorLabel, placeLabel, suburbLabel, waterLabel, houseNumber, halo: String

    /// Nothing here is red or strongly coloured: the call, the rigs and the water must be what stands out.
    public static let day = MapPalette(
        bg: "#F4F2EE", residential: "#F1EFEB", industrial: "#EBE9E6", wood: "#DCE6D6", grass: "#E3EBDC",
        water: "#BFD3E0", waterLine: "#AFC8D9", building: "#E0DBD2", buildingEdge: "#BEB7AB", roadEdge: "#C9C3B9",
        path: "#FFFFFF", service: "#FFFFFF", minor: "#FFFFFF", tertiary: "#FFFFFF", major: "#FBF0CC", motorway: "#F6E3A8",
        rail: "#8E8A84", roadLabel: "#3F3D39", majorLabel: "#24231F", placeLabel: "#33322F", suburbLabel: "#6E6A63",
        waterLabel: "#4D6B80", houseNumber: "#76716A", halo: "#FFFFFF")

    public static let night = MapPalette(
        bg: "#15181B", residential: "#1A1D21", industrial: "#1C1E22", wood: "#17211C", grass: "#18241E",
        water: "#0F1D29", waterLine: "#1A3042", building: "#22262B", buildingEdge: "#2E333A", roadEdge: "#15181B",
        path: "#353B42", service: "#2D3238", minor: "#394047", tertiary: "#48505A", major: "#5C646E", motorway: "#76808B",
        rail: "#434950", roadLabel: "#BFC5CC", majorLabel: "#E6E8EB", placeLabel: "#D6DADF", suburbLabel: "#8A929C",
        waterLabel: "#5B85A8", houseNumber: "#858D97", halo: "#15181B")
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
    static let font = "Noto Sans Regular"

    /// The letters shipped with the app, so that names draw with no signal (SIL Open Font License, see Fonts/OFL.txt).
    public static var builtInGlyphs: String {
        let fonts = Bundle.module.url(forResource: "MapFonts", withExtension: nil)?.absoluteString ?? ""
        return fonts + (fonts.hasSuffix("/") ? "" : "/") + "{fontstack}/{range}.pbf"
    }

    public static func json(_ palette: MapPalette, base: MapBase = .internet, glyphs: String = builtInGlyphs) -> Data {
        let style: [String: Any] = ["version": 8, "glyphs": glyphs, "sources": [source: ["type": "vector", "url": base.url]],
                                    "layers": layers(palette)]
        return (try? JSONSerialization.data(withJSONObject: style, options: .sortedKeys)) ?? Data()
    }

    private static func layers(_ p: MapPalette) -> [[String: Any]] {
        func layer(_ id: String, _ type: String, _ from: String, paint: [String: Any], layout: [String: Any] = [:],
                   classes: [String] = [], zoom: Double? = nil) -> [String: Any] {
            var layer: [String: Any] = ["id": id, "type": type, "source": source, "source-layer": from, "paint": paint, "layout": layout]
            if !classes.isEmpty { layer["filter"] = ["match", ["get", "class"], classes, true, false] }
            if let zoom { layer["minzoom"] = zoom }
            return layer
        }
        func width(_ stops: [(Double, Double)]) -> [Any] {
            ["interpolate", ["exponential", 1.4], ["zoom"]] + stops.flatMap { [$0.0, $0.1] as [Any] }
        }
        /// Every road's edge under every road's fill, so that they join where they meet.
        func roads(_ kinds: [(id: String, classes: [String], fill: String, stops: [(Double, Double)], zoom: Double?)]) -> [[String: Any]] {
            let round = ["line-cap": "round", "line-join": "round"]
            let edges = kinds.map { road in
                layer("\(road.id)-edge", "line", "transportation", paint: ["line-color": p.roadEdge, "line-width": width(road.stops.map { ($0.0, $0.1 + 2) })],
                      layout: round, classes: road.classes, zoom: road.zoom)
            }
            return edges + kinds.map { road in
                layer(road.id, "line", "transportation", paint: ["line-color": road.fill, "line-width": width(road.stops)],
                      layout: round, classes: road.classes, zoom: road.zoom)
            }
        }
        func words(_ id: String, _ from: String, field: Any, size: Double, color: String, layout: [String: Any] = [:],
                   classes: [String] = [], zoom: Double? = nil) -> [String: Any] {
            layer(id, "symbol", from, paint: ["text-color": color, "text-halo-color": p.halo, "text-halo-width": 1.5],
                  layout: ["text-field": field, "text-font": [font], "text-size": size].merging(layout) { $1 },
                  classes: classes, zoom: zoom)
        }
        let name: [Any] = ["coalesce", ["get", "name_en"], ["get", "name"]]
        let along: [String: Any] = ["symbol-placement": "line", "symbol-spacing": 300]
        var layers: [[String: Any]] = [["id": "land", "type": "background", "paint": ["background-color": p.bg]]]
        layers.append(layer("residential", "fill", "landuse", paint: ["fill-color": p.residential], classes: ["residential", "suburb", "neighbourhood"]))
        layers.append(layer("industrial", "fill", "landuse", paint: ["fill-color": p.industrial], classes: ["industrial", "commercial", "retail", "railway"]))
        layers.append(layer("wood", "fill", "landcover", paint: ["fill-color": p.wood], classes: ["wood", "forest"]))
        layers.append(layer("grass", "fill", "landcover", paint: ["fill-color": p.grass], classes: ["grass", "farmland", "wetland"]))
        layers.append(layer("park", "fill", "park", paint: ["fill-color": p.grass]))
        layers.append(layer("water", "fill", "water", paint: ["fill-color": p.water]))
        layers.append(layer("stream", "line", "waterway", paint: ["line-color": p.waterLine, "line-width": width([(12, 1), (18, 5)])]))
        layers.append(layer("runway", "line", "aeroway", paint: ["line-color": p.minor, "line-width": width([(11, 3), (17, 40)])],
                            classes: ["runway", "taxiway"]))
        layers.append(layer("building", "fill", buildings, paint: ["fill-color": p.building, "fill-outline-color": p.buildingEdge], zoom: 13.5))
        layers += roads([("path", ["path", "track"], p.path, [(15, 0.5), (19, 4)], 15),
                         ("service", ["service"], p.service, [(13, 0.8), (16, 4), (19, 16)], 13),
                         ("minor", ["minor"], p.minor, [(13, 1.5), (16, 7), (19, 30)], nil),
                         ("tertiary", ["tertiary"], p.tertiary, [(11, 1.5), (16, 9), (19, 34)], nil),
                         ("major", ["primary", "secondary", "trunk"], p.major, [(9, 1), (16, 11), (19, 38)], nil),
                         ("motorway", ["motorway"], p.motorway, [(9, 1.5), (16, 13), (19, 42)], nil)])
        layers.append(layer("rail", "line", "transportation", paint: ["line-color": p.rail, "line-width": width([(11, 1), (19, 3)])], classes: ["rail", "transit"]))
        layers.append(layer("rail-ties", "line", "transportation", paint: ["line-color": p.rail, "line-width": width([(14, 5), (19, 14)]), "line-dasharray": [0.12, 1.2]],
                            classes: ["rail", "transit"], zoom: 14))
        layers.append(words(firstWords, "housenumber", field: ["get", "housenumber"], size: 11, color: p.houseNumber, zoom: 17))
        layers.append(words("street-name", "transportation_name", field: name, size: 13, color: p.roadLabel, layout: along,
                            classes: ["minor", "service", "tertiary", "path"], zoom: 14))
        layers.append(words("main-street-name", "transportation_name", field: ["coalesce", ["get", "name_en"], ["get", "name"], ["get", "ref"]], size: 15,
                            color: p.majorLabel, layout: along, classes: ["primary", "secondary", "trunk", "motorway"], zoom: 12))
        layers.append(words("water-name", "water_name", field: name, size: 12, color: p.waterLabel))
        layers.append(words("town-name", "place", field: name, size: 15, color: p.placeLabel, classes: ["city", "town", "village"]))
        layers.append(words("area-name", "place", field: name, size: 13, color: p.suburbLabel, classes: ["suburb", "neighbourhood"]))
        return layers
    }
}
