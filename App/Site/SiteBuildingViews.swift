import SizeUpKit
import SwiftUI

/// Which building something here is filed under: the one taken, with a way to change it, or the question.
struct BuildingPick: View {
    let building: SiteBuilding
    let choice: SiteChoice?
    let pick: (SiteChoice) -> Void
    @State private var isChanging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let choice, !isChanging {
                HStack {
                    Label(choice.name, systemImage: choice.spot ? "mappin" : "building.2.fill").font(.title3.bold())
                    Spacer(minLength: 0)
                    if building.choices.count > 1 { Button("Change") { isChanging = true }.buttonStyle(.bordered).frame(minHeight: 44) }
                }
            } else {
                Text("Which building?").font(.title2.bold())
                if building.match == .nearest { Text("This spot is not inside one.").font(.headline) }
                ForEach(building.choices) { one in
                    BigButton(title: building.match == .nearest && !one.spot ? "Closest: \(one.name)" : one.name,
                              symbol: one.spot ? "mappin" : "building.2", isProminent: false) {
                        isChanging = false
                        pick(one)
                    }
                }
            }
        }
    }
}

extension SiteChoice {
    var name: String { label.isEmpty ? (spot ? "Not on the map" : "This building") : label }
}

/// The name of a place that no building on the map stands for.
struct PlaceName: View {
    @Binding var name: String

    var body: some View {
        TextField("Name of this place", text: $name).textFieldStyle(.roundedBorder).font(.title3).frame(minHeight: 44)
    }
}

/// On a page that adds something: the building it goes to, read for where it was begun and said before Save.
struct BuildingCheck: View {
    let sort: SiteDraft.Sort
    @Binding var lookup: SiteLookup
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if lookup == .reading {
                Label("Checking the building…", systemImage: "building.2").font(.headline)
            } else if lookup == .unchecked {
                if let choice = additions.drafts[sort]?.choice {
                    Label(choice.name, systemImage: "building.2.fill").font(.title3.bold())
                } else {
                    Label("Couldn't check the building. The app will ask before sending.", systemImage: "wifi.exclamationmark").font(.headline)
                }
            }
            if let building = lookup.building, let draft = additions.drafts[sort] {
                BuildingPick(building: building, choice: draft.choice) { one in
                    site.picks[draft.place] = one
                    additions.choose(one, at: draft.place)
                }
                if draft.choice?.spot == true {
                    PlaceName(name: .init { additions.drafts[sort]?.buildingName ?? "" } set: { name in additions.edit(sort) { $0.buildingName = name } })
                }
            }
        }
        .task(id: additions.drafts[sort]?.id) { await read() }
    }

    /// Asked again by itself, after longer each time, while the page is up.
    private func read() async {
        lookup = .reading
        var wait = 3
        while !Task.isCancelled {
            guard let hub = additions.hub, let place = additions.drafts[sort]?.place else { return }
            if let found = (try? await hub.record(at: place))?.building, !Task.isCancelled {
                // (one taken before may no longer be offered there)
                let taken = additions.drafts[sort]?.choice.flatMap { was in found.choices.first { $0.id == was.id } }
                additions.edit(sort) { $0.choice = taken ?? site.picks[place].flatMap { pick in found.choices.first { $0.id == pick.id } } ?? found.obvious }
                lookup = .known(found)
                return
            }
            if !Task.isCancelled { lookup = .unchecked }
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 30)
        }
    }
}

/// One that waits for the person to say where it belongs.
struct WhichBuilding: View {
    let item: SiteItem
    @Environment(SiteAdditions.self) private var additions
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss
    @State private var building: SiteBuilding?
    @State private var failure: HubFailure?
    /// "Not on the map" was taken, and its name is asked.
    @State private var spot: SiteChoice?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(item.name).font(.title2.bold())
                    SiteMap(look: .init(point: item.spot ?? item.place.point), outline: building?.outline ?? [], showsAll: true) { _, _ in }
                        .frame(height: 220).clipShape(.rect(cornerRadius: 12))
                    if let spot {
                        Label(spot.name, systemImage: "mappin").font(.title3.bold())
                        PlaceName(name: $name)
                        BigButton(title: "Send", symbol: "checkmark") { take(spot) }
                    } else if let building {
                        BuildingPick(building: building, choice: nil) { one in
                            if one.spot { spot = one } else { take(one) }
                        }
                    } else if let failure {
                        Text("Can't ask which building. \(failure == .unreachable ? "No connection." : failure.title)").font(.headline)
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
                .padding()
            }
            .navigationTitle("Which building?").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() }.tint(.primary) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { NewCallBar() }
        .onChange(of: route.arrivals) { dismiss() }
        .task {
            do throws(HubFailure) {
                guard let hub = additions.hub else { throw .notServed }
                building = try await hub.record(at: item.place).building
                if building == nil { failure = .busy }
            } catch { failure = error }
        }
    }

    private func take(_ choice: SiteChoice) {
        additions.file(item.id, under: choice, named: name)
        dismiss()
    }
}

/// The pin of one the hub found too far off, moved to where it belongs.
struct MovePin: View {
    let item: SiteItem
    @Environment(SiteAdditions.self) private var additions
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss
    @State private var spot: Point?
    @State private var building: SiteBuilding?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("Move the map until the cross is on it.").font(.headline)
                SiteMap(look: .init(point: item.place.point, zoom: 19), outline: building?.outline ?? []) { point, _ in spot = point }
                    .overlay { Crosshair() }
                BigButton(title: "Send", symbol: "checkmark") {
                    if let spot { additions.move(item.id, to: spot) }
                    dismiss()
                }
                .padding(.horizontal)
            }
            .padding(.bottom, 8)
            .navigationTitle(item.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() }.tint(.primary) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { NewCallBar() }
        .onChange(of: route.arrivals) { dismiss() }
        .task { building = (try? await additions.hub?.record(at: item.place))?.building }
    }
}
