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
            MapView(content: shown(map), frame: framing.frame, showsUser: showsUser, name: "Map",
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
        case .rigs(let ids):
            let rigs = ids.compactMap { id in map.rigs.first { $0.id == id } }
            if !rigs.isEmpty {
                MapCard(close: { self.picked = nil }) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(rigs) { rig in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(rig.name).font(.headline)
                                if !rig.status.isEmpty { Text(rig.status) }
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
        case .hydrant, .layer, .closure, .site:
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
