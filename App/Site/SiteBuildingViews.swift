import SizeUpKit
import SwiftUI

/// Which building something here is filed under: the one taken, with a way to change it, or the question.
struct BuildingPick: View {
    let building: SiteBuilding
    let choice: SiteChoice?
    /// Opens the full map, where the place itself can be changed.
    var onMap: (() -> Void)?
    let pick: (SiteChoice) -> Void
    @State private var isChanging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let choice, !isChanging {
                HStack {
                    Label(choice.name, systemImage: choice.spot ? "mappin" : "building.2.fill").font(.title3.bold())
                    Spacer(minLength: 0)
                    if building.choices.count > 1 || onMap != nil {
                        Button("Change") { isChanging = true }.buttonStyle(.bordered).frame(minHeight: 44).accessibilityLabel("Change building")
                    }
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
                if let onMap {
                    ChooseOnMapButton {
                        isChanging = false
                        onMap()
                    }
                }
            }
        }
    }
}

private struct ChooseOnMapButton: View {
    let action: () -> Void

    var body: some View { BigButton(title: "Choose on the map", symbol: "map", isProminent: false, action: action) }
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

/// On a page that adds something: the building it goes to, read for its place and said before Save.
struct BuildingCheck: View {
    let sort: SiteDraft.Sort
    @Binding var lookup: SiteLookup
    /// The person has to say which building before it can be saved.
    @Binding var isAsking: Bool
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    /// The pin is inside another building than the one taken.
    @State private var other: (spot: Point, choice: SiteChoice)?
    /// The one the person said no to.
    @State private var passed: String?
    @State private var isOnMap = false

    private struct Place: Hashable { let id: String?, place: SitePlace? }
    private struct Pin: Hashable { let spot: Point?, choice: String?, isKnown: Bool }

    var body: some View {
        let draft = additions.drafts[sort]
        VStack(alignment: .leading, spacing: 8) {
            if lookup == .reading {
                Label("Checking the building…", systemImage: "building.2").font(.headline)
            } else if lookup == .unchecked {
                if let choice = draft?.choice {
                    Label(choice.name, systemImage: "building.2.fill").font(.title3.bold())
                } else {
                    Label("Couldn't check the building. The app will ask before sending.", systemImage: "wifi.exclamationmark").font(.headline)
                }
                ChooseOnMapButton { isOnMap = true }
            }
            if let building = lookup.building, let draft {
                if let other, other.spot == draft.spot {
                    Text("The pin is on another building. Which is it?").font(.title3.bold())
                    BigButton(title: other.choice.name, symbol: "building.2.fill", isProminent: false) { relocate(to: other.spot) }
                    BigButton(title: "Keep \(draft.choice?.name ?? "")", symbol: "arrow.uturn.backward", isProminent: false) {
                        passed = other.choice.id
                        ask(nil)
                    }
                } else {
                    BuildingPick(building: building, choice: draft.choice, onMap: { isOnMap = true }) { one in
                        site.picks[draft.place] = one
                        additions.choose(one, at: draft.place)
                    }
                    // (a note has nowhere to keep a place's name)
                    if draft.choice?.spot == true, sort != .note {
                        PlaceName(name: .init { additions.drafts[sort]?.buildingName ?? "" } set: { name in additions.edit(sort) { $0.buildingName = name } })
                    }
                }
            }
        }
        .task(id: Place(id: draft?.id, place: draft?.place)) { await read() }
        .task(id: Pin(spot: draft?.spot, choice: draft?.choice?.id, isKnown: lookup.building != nil)) { await lookUnderPin() }
        .fullScreenCover(isPresented: $isOnMap) {
            if let draft { ChooseOnMap(from: draft.spot) { relocate(to: $0.point, address: $0.address) } }
        }
    }

    private func relocate(to point: Point, address: String = "") {
        ask(nil)
        passed = nil
        guard let old = additions.drafts[sort]?.place else { return }
        lookup = .reading
        if let new = additions.relocate(sort, to: point, address: address) { site.moved(from: old, to: new) }
    }

    private func ask(_ question: (spot: Point, choice: SiteChoice)?) {
        other = question
        isAsking = question != nil
    }

    private func lookUnderPin() async {
        ask(nil)
        guard let draft = additions.drafts[sort], let building = lookup.building else { return }
        if draft.isBeyondReach { return relocate(to: draft.spot) }
        // (not for every place the map passes over)
        guard draft.isOff(building), (try? await Task.sleep(for: .milliseconds(700))) != nil,
              let under = (try? await additions.hub?.record(at: SitePlace(draft.spot)))?.building, !Task.isCancelled,
              let one = draft.otherBuilding(at: under), one.id != passed else { return }
        ask((draft.spot, one))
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

private extension SiteItem {
    var isNote: Bool { if case .note = what { true } else { false } }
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
                            if one.spot, !item.isNote { spot = one } else { take(one) }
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
