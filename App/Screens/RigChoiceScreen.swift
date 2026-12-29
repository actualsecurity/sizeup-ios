import SizeUpKit
import SwiftUI

/// Which firehouse, then which rig, for a driver or an officer. "To station" is said already: each tap here adds to it.
struct RigChoiceScreen: View {
    let call: SizeUp.ID
    @Environment(Crew.self) private var crew
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Place] = []

    /// Where the person is on duty comes first.
    private func firehouses(_ choice: RigChoice) -> [Place] {
        let duty = crew.knownDuty?.place?.id
        return choice.firehouses.filter { $0.id == duty } + choice.firehouses.filter { $0.id != duty }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let choice = crew.coming[call]?.rigChoice {
                    if choice.isOwnList, choice.rigs.isEmpty { Text("None of your rigs is free").font(.headline) }
                    ForEach(firehouses(choice), id: \.id) { place in
                        Button {
                            // (what was picked at another one goes)
                            if crew.getting(call)?.place != place.id { say(.init(place: place.id)) }
                            path = [place]
                        } label: { FirehouseRow(place: place, rigs: choice.rigs(at: place.id), isPicked: crew.getting(call)?.place == place.id) }
                    }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .top, spacing: 0) { Banners(call: call) }
            .navigationTitle("Which station?")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Place.self) { place in
                RigsAtFirehouse(call: call, place: place) { rig in
                    let new = Statement.Getting(place: place.id, rig: rig)
                    if crew.getting(call) != new { say(new) }
                    dismiss()
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        // (the call closed, or the person said something else on another phone)
        .onChange(of: isOver) { if isOver { dismiss() } }
    }

    private var isOver: Bool { crew.coming[call]?.rigChoice == nil || crew.mine(call) != .toStation }

    private func say(_ getting: Statement.Getting) { crew.say(.answer(.toStation, call: call, getting: getting)) }
}

private struct FirehouseRow: View {
    let place: Place
    let rigs: [RigChoice.Rig]
    let isPicked: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(place.name).font(.title3.bold())
                if !rigs.isEmpty { Text(rigs.map(\.name).joined(separator: ", ")).font(.subheadline).foregroundStyle(.quiet) }
            }
            Spacer()
            if isPicked { Image(systemName: "checkmark").accessibilityHidden(true) }
            Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
        }
        .frame(minHeight: 52)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

private struct RigsAtFirehouse: View {
    let call: SizeUp.ID
    let place: Place
    let pick: (String?) -> Void
    @Environment(Crew.self) private var crew

    var body: some View {
        let choice = crew.coming[call]?.rigChoice
        let here = choice?.rigs(at: place.id) ?? [], unplaced = choice?.rigs(at: nil) ?? []
        List {
            if here.isEmpty, unplaced.isEmpty { Text("No rigs available").foregroundStyle(.quiet) }
            ForEach(here) { row($0) }
            if !unplaced.isEmpty { SwiftUI.Section { ForEach(unplaced) { row($0) } } header: { ListHeading(title: "No station set") } }
            Button { pick(nil) } label: { Text("No rig").font(.headline).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(.rect) }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) { Banners(call: call) }
        .navigationTitle(place.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ rig: RigChoice.Rig) -> some View {
        let others = crew.coming[call]?.getting(rig.id) ?? [], isPicked = crew.getting(call)?.rig == rig.id
        return Button { pick(rig.id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(rig.name).font(.title3.bold())
                    if !rig.title.isEmpty { Text(rig.title).font(.subheadline).foregroundStyle(.quiet) }
                    if rig.isDue { Text("Dispatched").font(.subheadline.bold()) }
                    if rig.isSpare { Text("Spare").font(.subheadline.bold()) }
                    // (still to be had: a driver and an officer ride together)
                    if !others.isEmpty { Label(others.map { [$0.name, $0.after(isChief: false).unit].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: ", "), systemImage: "person.fill").font(.subheadline.bold()) }
                }
                Spacer()
                if isPicked { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .frame(minHeight: 52)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
    }
}
