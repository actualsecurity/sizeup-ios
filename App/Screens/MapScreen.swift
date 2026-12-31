import CoreLocation
import MapLibre
import SizeUpKit
import SwiftUI

/// The Map page: open calls, rigs, firehouses and who is on the way, over our area.
struct MapScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Route.self) private var route
    @Environment(\.scenePhase) private var phase
    /// Kept while other tabs are in front: the view the person moved to stays.
    @State private var framing = MapFraming()
    @State private var picked: MapPick?
    @State private var whereabouts = Whereabouts()
    /// Where the phone is shows only where iOS already lets the app have it, or once it was asked for here.
    @State private var showsUser = [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways].contains(CLLocationManager().authorizationStatus)
    @AppStorage("areaMap.rigs") private var isShowingRigs = true
    @AppStorage("areaMap.firehouses") private var isShowingFirehouses = true

    private var isInFront: Bool { phase == .active && route.place == .map && route.sheet == nil }

    var body: some View {
        // (by the clock too: a place grows old while nothing comes in)
        TimelineView(.periodic(from: .now, by: 10)) { time in
            let map = AreaMap(calls: live.calls, units: live.units, places: live.places, firehouses: crew.roster?.firehouses ?? [],
                              people: live.people.map { live.marked($0) }, now: live.now(time.date))
            TodaysMap(content: shown(map), frame: framing.frame, showsUser: showsUser, name: "Map",
                      covered: EdgeInsets(top: 60, leading: 0, bottom: 0, trailing: 56),
                      onPick: { picked = $0 }, onMoved: { framing.moved() })
                .ignoresSafeArea(edges: .horizontal)
                .overlay(alignment: .top) { if live.canLookUp { search } }
                .overlay(alignment: .bottomTrailing) { buttons(map) }
                .safeAreaInset(edge: .bottom, spacing: 0) { if let picked { card(picked, on: map) } }
                .onChange(of: map, initial: true) { framing.see(map) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { Banners(isPage: true) }
        .followingRigs(live, while: isInFront)
    }

    private func shown(_ map: AreaMap) -> AreaMap {
        var map = map
        if !isShowingRigs { (map.rigs, map.people) = ([], []) }
        if !isShowingFirehouses { map.firehouses = [] }
        return map
    }

    private var search: some View {
        Button { route.sheet = .lookUp } label: {
            Label("Address or place", systemImage: "magnifyingglass")
                .font(.title3).foregroundStyle(.quiet)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, 12)
                .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 12))     // (solid: read over any map)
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
            } label: { MapButtonFace(sign: "square.3.layers.3d") }
                .accessibilityLabel("Layers")
            Button {
                Task {
                    await whereabouts.look()
                    guard let here = whereabouts.here else { return }
                    showsUser = true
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
                        if !rig.status.isEmpty { Text(rig.status).font(.headline) }
                        if let call = rig.call.flatMap({ live.listed($0) }) { Text(call.address) }
                        PlaceAge(sureness: rig.sureness)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        case .firehouse(let id):
            if let house = map.firehouses.first(where: { $0.id == id }) {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(house.name).font(.title3.weight(.semibold))
                        // (none listed says nothing while no place has been read)
                        if house.rigs.isEmpty { Text(live.places.isEmpty ? "Rigs not known" : "No rigs in quarters").foregroundStyle(.quiet) }
                        ForEach(house.rigs) { rig in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(rig.name).font(.headline)
                                Text(rig.isOutOfService ? String(localized: "OOS") : rig.status)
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
        case .hydrant, .layer, .closure:
            EmptyView()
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
            .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 10))
            .contentShape(.rect)
    }
}

/// Stands in for `MapView` until that is in: the same values in and out. Calls and firehouses have the map's new
/// signs; rigs and people the call map's marks.
private struct TodaysMap: UIViewRepresentable {
    let content: AreaMap
    let frame: MapFrame?
    let showsUser: Bool
    let name: LocalizedStringResource
    let covered: EdgeInsets
    let onPick: (MapPick) -> Void
    let onMoved: () -> Void
    @Environment(\.colorScheme) private var scheme

    func makeUIView(context: Context) -> FramedMap {
        let map = FramedMap(frame: .zero, styleURL: style)
        map.delegate = context.coordinator
        map.allowsRotating = false
        map.allowsTilting = false
        map.logoView.isHidden = true                      // (the attribution button stays: OpenStreetMap requires it)
        map.isAccessibilityElement = true
        map.accessibilityLabel = String(localized: name)
        return map
    }

    func updateUIView(_ map: FramedMap, context: Context) {
        let last = context.coordinator
        if map.styleURL != style { map.styleURL = style }
        if map.showsUserLocation != showsUser { map.showsUserLocation = showsUser }
        last.onPick = onPick
        last.onMoved = onMoved
        let theme: MapTheme = scheme == .dark ? .night : .day
        if content != last.content || theme != last.theme {
            (last.content, last.theme) = (content, theme)
            map.removeAnnotations(map.annotations ?? [])
            last.picks = [:]
            var said: [String] = []
            last.icons = [:]
            func add(_ annotation: MLNPointAnnotation, _ pick: MapPick, saying words: String, sign: MapIcon? = nil) {
                last.icons[ObjectIdentifier(annotation)] = sign
                last.picks[ObjectIdentifier(annotation)] = pick
                said.append(words)
                map.addAnnotation(annotation)
            }
            for house in content.firehouses {
                add(CallMap.Pin(title: house.name, detail: "", point: house.point, sign: .firehouse).annotation, .firehouse(house.id), saying: house.name, sign: .firehouse)
            }
            for call in content.calls {
                add(CallMap.Pin(title: call.address, detail: "", point: call.point, sign: .call).annotation, .call(call.id), saying: "\(call.kind), \(call.address)",
                    sign: .call(MapCallKind(kind: call.kind, detail: call.detail), isQuiet: !call.isOurs && !call.isEmergency))
            }
            for rig in content.rigs { add(RigAnnotation(rig.mark), .rig(rig.id), saying: rig.name) }
            for person in content.people { add(PersonAnnotation(person), .person(person.id), saying: person.spoken) }
            map.said = said.joined(separator: ". ")
        }
        if let frame, frame.turn != last.turn {
            last.turn = frame.turn
            map.margin = UIEdgeInsets(top: covered.top + 28, left: covered.leading + 56, bottom: covered.bottom + 42, right: covered.trailing + 28)
            map.frameOn(.init(sw: .init(latitude: frame.area.south, longitude: frame.area.west),
                              ne: .init(latitude: frame.area.north, longitude: frame.area.east)))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var style: URL {
        URL(string: "https://tiles.openfreemap.org/styles/\(scheme == .dark ? "fiord" : "liberty")")!
    }

    /// MapLibre calls its delegate on the main thread, but does not say so to Swift.
    @MainActor final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate {
        var content: AreaMap?
        var theme = MapTheme.day
        var icons: [ObjectIdentifier: MapIcon] = [:]
        var turn = 0
        var picks: [ObjectIdentifier: MapPick] = [:]
        var onPick: (MapPick) -> Void = { _ in }
        var onMoved: () -> Void = {}
        private let marks = CallMap.Coordinator()

        func mapView(_ map: MLNMapView, viewFor annotation: any MLNAnnotation) -> MLNAnnotationView? {
            guard let icon = icons[ObjectIdentifier(annotation as AnyObject)] else { return marks.mapView(map, viewFor: annotation) }
            let image = UIImageView(image: icon.image(theme))
            let view = MLNAnnotationView(reuseIdentifier: nil)
            view.frame = image.bounds
            view.addSubview(image)
            // (a call's point is the tip of its tail; calls over everything)
            if case .call = icon {
                view.centerOffset = CGVector(dx: 0, dy: -image.bounds.height / 2)
                view.layer.zPosition = 2
            } else {
                view.layer.zPosition = 0.2
            }
            return view
        }

        func mapView(_: MLNMapView, annotationCanShowCallout _: any MLNAnnotation) -> Bool { false }

        func mapView(_ map: MLNMapView, didSelect annotation: any MLNAnnotation) {
            map.deselectAnnotation(annotation, animated: false)
            if let pick = picks[ObjectIdentifier(annotation as AnyObject)] { onPick(pick) }
        }

        func mapView(_ map: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated _: Bool) {
            guard !reason.isDisjoint(with: [.gesturePan, .gesturePinch, .gestureZoomIn, .gestureZoomOut, .gestureOneFingerZoom]) else { return }
            (map as? FramedMap)?.letGo()
            onMoved()
        }
    }
}
