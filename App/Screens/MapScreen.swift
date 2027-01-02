import CoreLocation
import MapLibre
import SizeUpKit
import SwiftUI

/// The Map page: open calls, rigs, firehouses and who is on the way, over our area, with its hydrants, road closures
/// and buildings that have site information.
struct MapScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Route.self) private var route
    @Environment(MapData.self) private var data
    @Environment(HubLayers.self) private var hubLayers
    @Environment(SiteSession.self) private var site
    @Environment(\.scenePhase) private var phase
    /// Kept while other tabs are in front: the view the person moved to stays.
    @State private var framing = MapFraming()
    @State private var picked: MapPick?
    @State private var whereabouts = Whereabouts()
    /// Where the phone is shows only where iOS already lets the app have it, or once it was asked for here.
    @State private var showsUser = [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways].contains(CLLocationManager().authorizationStatus)
    @AppStorage("areaMap.rigs") private var isShowingRigs = true
    @AppStorage("areaMap.firehouses") private var isShowingFirehouses = true
    @AppStorage("areaMap.hydrants") private var isShowingHydrants = true
    @AppStorage("areaMap.closures") private var isShowingClosures = true
    @AppStorage("areaMap.sites") private var isShowingSites = true
    // (off until asked for: they matter on a call by the road or the tracks, which its own map shows)
    @AppStorage("areaMap.highway") private var isShowingHighway = false
    @AppStorage("areaMap.railroad") private var isShowingRailroad = false
    /// The view the map last came to rest on.
    @State private var view: (area: MapArea, zoom: Double)?
    @State private var outlines: MapOutlines?
    @State private var marks: [MapLayers.Mark] = []
    @State private var filesChanged = 0
    @State private var isListingRoads = false

    private var isInFront: Bool { phase == .active && route.place == .map && route.sheet == nil }

    var body: some View {
        // (by the clock too: a place grows old while nothing comes in)
        TimelineView(.periodic(from: .now, by: 10)) { time in
            let map = AreaMap(calls: live.calls, units: live.units, places: live.places,
                              firehouses: data.objects.firehouses?.houses ?? crew.roster?.firehouses ?? [],
                              people: live.people.map { live.marked($0) }, now: live.now(time.date))
            let roads = isShowingClosures ? data.objects.roadsShown : nil
            let hydrants = isShowingHydrants ? data.hydrants(in: view?.area, zoom: view?.zoom ?? 0) : []
            let sites = isShowingSites ? data.sites : []
            MapView(content: shown(map), hydrants: hydrants, layers: marks, closures: roads?.drawn.map(MapClosure.init) ?? [],
                    sites: sites, outlines: outlines, frame: framing.frame, showsUser: showsUser, name: "Map",
                    covered: EdgeInsets(top: 60, leading: 0, bottom: 0, trailing: 56),
                    picked: picked, onPick: { picked = $0 }, onMoved: { framing.moved() },
                    // (told while the map is being drawn too: kept a moment later)
                    onSettled: { area, zoom in Task { view = (area, zoom) } })
                .ignoresSafeArea(edges: .horizontal)
                .overlay(alignment: .top) {
                    VStack(spacing: 0) {
                        if live.canLookUp { search }
                        notes(roads, hydrants: hydrants)
                    }
                }
                .overlay(alignment: .bottomTrailing) { buttons(map) }
                .safeAreaInset(edge: .bottom, spacing: 0) { if let picked { card(picked, on: map) } }
                .onChange(of: map, initial: true) {
                    framing.see(map)
                    // (a rig that is back in quarters has left the map, and its card with it)
                    if case .rig(let id) = picked, !map.rigs.contains(where: { $0.id == id }) { picked = nil }
                }
        }
        .safeAreaInset(edge: .top, spacing: 0) { Banners(isPage: true) }
        .followingRigs(live, while: isInFront)
        .task(id: isInFront) { if isInFront { await data.follow() } }
        .onReceive(NotificationCenter.default.publisher(for: .mapDataChanged).receive(on: DispatchQueue.main)) { _ in filesChanged += 1 }
        .task(id: Looked(area: view?.area, zoom: view?.zoom, isOn: data.features?["map_outlines"], files: filesChanged)) {
            let found = await data.outlines(in: view?.area, zoom: view?.zoom ?? 0)
            if !Task.isCancelled { outlines = found }
        }
        .task(id: Marked(area: view?.area, zoom: view?.zoom, highway: isShowingHighway, railroad: isShowingRailroad,
                         versions: hubLayers.layers.map(\.version))) { await mark() }
        .sheet(isPresented: $isListingRoads) { MapRoadsList() }
    }

    private struct Looked: Equatable {
        let area: MapArea?
        let zoom: Double?
        let isOn: Bool?
        let files: Int
    }

    private struct Marked: Equatable {
        let area: MapArea?
        let zoom: Double?
        let highway, railroad: Bool
        let versions: [String]
    }

    /// The exits, mileposts and poles of the view, off the main thread.
    private func mark() async {
        var groups: Set<MapLayers.Group> = []
        if isShowingHighway { groups.insert(.highway) }
        if isShowingRailroad { groups.insert(.railroad) }
        guard !groups.isEmpty, let view, let layers = await MapLayers.builtIn.value else {
            marks = []
            return
        }
        let theirs = hubLayers.layers
        let found = await Task.detached(priority: .userInitiated) { 
            layers.marks(in: view.area, groups: groups, hub: theirs) { view.zoom >= $0.fromZoom }
        }.value
        if !Task.isCancelled { marks = found }
    }

    /// What must be read with the map: that closures are missing or the list may be short, the closed streets with no
    /// place to draw, and how old the hydrants on it are.
    @ViewBuilder private func notes(_ roads: MapRoads.Shown?, hydrants: [Hydrant]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let roads {
                Button { isListingRoads = true } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let warning = roads.warning { Label(warning, systemImage: "exclamationmark.triangle.fill") }
                            if roads.isSavedCopy { Text("Closures: saved copy") }
                            if let since = roads.since { Text("Closures as of \(since.dayAndClock)") }
                            if !roads.alsoClosed.isEmpty {
                                Text("Also closed: \(roads.alsoClosed.map(\.road).joined(separator: ", "))").lineLimit(2)
                            }
                            if roads.warning == nil, roads.alsoClosed.isEmpty { Text("Road closures") }
                        }
                        .multilineTextAlignment(.leading)
                        Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint("Lists them")
                .modifier(MapNote())
            } else if isShowingClosures, data.objects.isRoadsUnread || data.isUnanswered {
                Label("Road closures not available", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .modifier(MapNote())
            }
            if isShowingHydrants, data.objects.isHydrantsUnread || data.isUnanswered && data.objects.hydrants == nil {
                Label("Hydrants not available", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .modifier(MapNote())
            }
            if !hydrants.isEmpty, let since = data.objects.oldSince(.hydrants) {
                Label(since == .distantPast ? String(localized: "Hydrants: saved copy") : String(localized: "Hydrants as of \(since.dayAndClock)"),
                      systemImage: "clock")
                    .font(.subheadline)
                    .modifier(MapNote())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.top, live.canLookUp ? 0 : 8)
    }

    private func shown(_ map: AreaMap) -> AreaMap {
        var map = map
        if !isShowingRigs { (map.rigs, map.people) = ([], []) }
        if !isShowingFirehouses { map.firehouses = [] }
        return map
    }

    private var zooms: MapLookFile.Zooms { MapLookFile.shared.zooms }

    private var search: some View {
        Button { route.sheet = .lookUp } label: {
            Label("Address or place", systemImage: "magnifyingglass")
                .font(.title3).foregroundStyle(.quiet)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, 12)
                .modifier(MapControl(corner: 12))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(8)
    }

    private func buttons(_ map: AreaMap) -> some View {
        VStack(spacing: 8) {
            Menu {
                Toggle("Rigs", isOn: $isShowingRigs)
                Toggle("Firehouses", isOn: $isShowingFirehouses)
                // (always all of them, in the website's order; one that can't show says why)
                layer("Highway exits and mileposts", $isShowingHighway, from: zooms.exits)
                layer("Railroad mileposts and poles", $isShowingRailroad, from: zooms.mileposts)
                // (the credit the data asks for, over what it is about)
                SwiftUI.Section(data.objects.hydrants?.credit ?? "") {
                    layer("Hydrants", $isShowingHydrants, from: zooms.hydrantClass,
                          missing: data.objects.hydrants == nil ? lack(data.objects.isHydrantsUnread, String(localized: "Hydrants not available")) : nil)
                }
                layer("Road closures", $isShowingClosures,
                      missing: data.objects.roads == nil ? lack(data.objects.isRoadsUnread, String(localized: "Road closures not available")) : nil)
                layer("Site information", $isShowingSites, from: zooms.sitePoints,
                      missing: data.objects.sites == nil ? lack(false, "", isServed: data.features?["site_info"]) : nil)
            } label: { MapButtonFace(sign: "square.3.layers.3d") }
                // (in the order written, from the top, as on the website, wherever the menu opens)
                .menuOrder(.fixed)
                .accessibilityLabel("Layers")
            Button {
                Task {
                    await whereabouts.look()
                    guard let here = whereabouts.here else { return }
                    (showsUser, picked) = (true, nil)
                    framing.to(here.point)
                }
            } label: { MapButtonFace(sign: whereabouts.isLooking ? "location.fill" : "location") }
                .disabled(whereabouts.isLooking)
                .accessibilityLabel("My location")
            Button { framing.back(map) } label: { MapButtonFace(sign: "scope") }
                .accessibilityLabel("Show all")
        }
        .tint(.primary)
        .padding(8)
        .padding(.bottom, 24)          // (clear of the map's credit)
    }

    /// Why there is nothing of a layer.
    private func lack(_ isUnread: Bool, _ failed: String, isServed: Bool? = nil) -> String {
        if isUnread || data.isUnanswered && !failed.isEmpty { return failed }
        let features = data.features ?? [:]
        let isServed = features.isEmpty || features["map_objects"] == true && isServed != false
        return isServed ? String(localized: "Loading") : String(localized: "Not available yet")
    }

    private func layer(_ name: LocalizedStringResource, _ isOn: Binding<Bool>, from zoom: Double = 0, missing: String? = nil) -> some View {
        let isHidden = isOn.wrappedValue && (view?.zoom ?? zoom) < zoom
        return MapLayerToggle(name: String(localized: name), isOn: isOn, missing: missing, isZoomedOut: isHidden)
    }

    /// Nothing for one that has gone from the map.
    @ViewBuilder private func card(_ picked: MapPick, on map: AreaMap) -> some View {
        switch picked {
        case .call(let id):
            if let call = live.listed(id), map.calls.contains(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    Button { route.go(toCall: id) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(call.title).font(.headline)
                                Text(call.address).font(.title3.weight(.semibold))
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Opens the call")
                }
            }
        case .rig(let id):
            if let rig = map.rigs.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rig.name).font(.title3.weight(.semibold))
                        if !rig.status.isEmpty { Text(rig.said).font(.headline).foregroundStyle(rig.isUnconfirmed ? Color.quiet : .primary) }
                        if let call = rig.call.flatMap({ live.listed($0) }) { Text(call.address) }
                        PlaceAge(sureness: rig.sureness)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        case .rigs(let ids):
            let rigs = ids.compactMap { id in map.rigs.first { $0.id == id } }
            if !rigs.isEmpty {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(rigs) { rig in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(rig.name).font(.headline)
                                if !rig.status.isEmpty { Text(rig.said).foregroundStyle(rig.isUnconfirmed ? Color.quiet : .primary) }
                                PlaceAge(sureness: rig.sureness)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        case .several(let lines):
            MapCard(close: { self.picked = nil }) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
                }
                .accessibilityElement(children: .combine)
            }
        case .firehouse(let id):
            if let house = map.firehouses.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(house.name).font(.title3.weight(.semibold))
                        // (none listed says nothing while no place has been read)
                        let sent = map.sent(from: house.id)
                        if house.rigs.isEmpty, sent.isEmpty { Text(live.places.isEmpty ? "Rigs not known" : "No rigs in quarters").foregroundStyle(.quiet) }
                        // (sent and not heard from: written beside the sign, so opened from here)
                        ForEach(sent) { rig in
                            Button { self.picked = .rig(rig.id) } label: {
                                HStack(spacing: 8) {
                                    Text(rig.name).font(.headline)
                                    Text(rig.said).foregroundStyle(rig.isUnconfirmed ? Color.quiet : .primary)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                                }
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                        }
                        ForEach(house.rigs) { rig in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(rig.name).font(.headline)
                                Text(rig.isOutOfService ? String(localized: "OOS") : rig.status)
                                // (in quarters is where it belongs: only an old live place is said)
                                if case .stale = rig.sureness { PlaceAge(sureness: rig.sureness) }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        case .person(let id):
            if let person = map.people.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(person.written).font(.headline)
                        Text("On the way for \(person.rig)")
                        if person.isStale { Label("Old position", systemImage: "clock").foregroundStyle(.quiet) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        case .hydrant(let id):
            if let hydrant = data.objects.hydrants?.hydrants.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hydrant.number.isEmpty ? hydrant.name : String(localized: "Hydrant \(hydrant.number)")).font(.title3.weight(.semibold))
                        if let warning = hydrant.warning {
                            Text(warning).font(.headline).foregroundStyle(hydrant.status.hasNoWater ? Color.emergency : .primary)
                        }
                        if !hydrant.facts.isEmpty { Text(hydrant.facts) }
                        if let since = data.objects.oldSince(.hydrants), since != .distantPast { Text("As of \(since.dayAndClock)").foregroundStyle(.quiet) }
                        if let credit = data.objects.hydrants?.credit { Text(credit).font(.footnote).foregroundStyle(.quiet) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        case .closure(let id):
            if let roads = data.objects.roadsShown, let road = roads.drawn.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) { RoadLines(road: road, age: roads.age) }
            }
        case .site(let id):
            if let found = data.objects.sites?.sites.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    Button {
                        site.path = [.place(SitePlace(found.point))]
                        route.sheet = .site
                    } label: {
                        HStack {
                            Text("Site information").font(.title3.weight(.semibold))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        case .layer(let mark):
            MapCard(close: { self.picked = nil }) { Text(mark.title).font(.title3.weight(.semibold)) }
        }
    }
}

/// How old a rig's place is. An old one looks old, and an estimate says so.
private struct PlaceAge: View {
    let sureness: RigMark.Sureness

    var body: some View {
        switch sureness {
        case .live: Label("Live", systemImage: "dot.radiowaves.left.and.right")
        case .stale(let minutes): Label("\(minutes) min old", systemImage: "clock").foregroundStyle(.quiet)
        case .estimated: Label("Estimated, not from the rig", systemImage: "questionmark.circle").foregroundStyle(.quiet)
        }
    }
}

/// A row of a map's Layers menu. One that can't show is off and says why; one the zoom hides says that.
struct MapLayerToggle: View {
    let name: String
    @Binding var isOn: Bool
    var missing: String? = nil
    var isZoomedOut = false

    var body: some View {
        Toggle(isOn: missing == nil ? $isOn : .constant(false)) {
            Text(name)
            if let missing { Text(missing) } else if isZoomedOut { Text("Zoom in to see") }
        }
        .disabled(missing != nil)
    }
}

/// A control that stands out on any map: solid, a step lighter than the ground at night, and with an edge.
private struct MapControl: ViewModifier {
    let corner: CGFloat

    func body(content: Content) -> some View {
        content
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: corner))
            .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(Color.primary.opacity(0.4), lineWidth: 1))
    }
}

/// A strip read over any map.
private struct MapNote: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 10))
    }
}

private struct MapCard<Content: View>: View {
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            content.frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44).contentShape(.rect) }
                .foregroundStyle(.quiet)
                .accessibilityLabel("Close")
        }
        .padding(12)
        .background(Color(uiColor: .systemBackground))
    }
}

private struct MapButtonFace: View {
    let sign: String

    var body: some View {
        Image(systemName: sign).font(.title2).frame(width: 48, height: 48)
            .modifier(MapControl(corner: 10))
            .contentShape(.rect)
    }
}
