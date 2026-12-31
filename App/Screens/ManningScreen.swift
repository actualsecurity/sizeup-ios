import SizeUpKit
import SwiftUI

/// Who there is for a rig, in two or three words and a number. Beside its status, never instead of it.
struct ManningWords: View {
    let manning: Manning
    /// A chief's own car: of who is in the area there is nothing to say.
    let isChief: Bool
    var isTrailing = false

    var body: some View {
        VStack(alignment: isTrailing ? .trailing : .leading, spacing: 1) {
            // (a Label in a list keeps its symbol in a column of its own, far from the word)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: manning.symbol).accessibilityHidden(true)
                Text(manning.title)
            }
            .font(.headline).foregroundStyle(manning.color)
            let counts = manning.counts(isChief: isChief)
            // (all of it, on two lines where one is too short)
            if !counts.isEmpty { Text(counts).font(.subheadline).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true) }
        }
        .multilineTextAlignment(isTrailing ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Who that is. The hub names those who drive it; of the others it says how many.
struct ManningScreen: View {
    let id: Rig.ID
    @Environment(LiveHub.self) private var live
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let unit = live.units.first { $0.id == id }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let unit {
                        VStack(alignment: .leading, spacing: 2) {
                            if !unit.title.isEmpty { Text(unit.title).foregroundStyle(.quiet) }
                            let isUnconfirmed = live.isUnconfirmed(unit)
                            Text.status(unit.status).font(.title3).fontWeight(isUnconfirmed ? .regular : .bold)
                                .foregroundStyle(isUnconfirmed ? Color.quiet : .primary)
                            if isUnconfirmed { Text("Not confirmed").font(.subheadline).foregroundStyle(.quiet) }
                            if let since = unit.since { Text("Since \(since.day(from: live.now()))").foregroundStyle(.quiet) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if let unit, let manning = unit.manning { people(manning, isChief: unit.kind == "chief") } else {
                        Text("Nobody known").font(.headline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle(unit?.name ?? "").navigationBarTitleDisplayMode(.inline)
            .callDestination()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.medium, .large])
        // (at half height it would be glass, with what lies behind it showing through the words)
        .presentationBackground(Color(.systemBackground))
    }

    @ViewBuilder private func people(_ manning: Manning, isChief: Bool) -> some View {
        Label(manning.title, systemImage: manning.symbol).font(.title2.bold()).foregroundStyle(manning.color)
        if !manning.by.isEmpty {
            Section(title: isChief ? "On duty" : manning.state == .couldBe ? "On duty, can drive it" : manning.by.count == 1 ? "Driver" : "Drivers") {
                ForEach(manning.by) { person($0) }
            }
        }
        if !manning.coming.isEmpty {
            Section(title: manning.coming.count == 1 ? "Driver coming" : "Drivers coming") {
                ForEach(manning.coming) { one in
                    HStack(alignment: .firstTextBaseline) {
                        person(one.member)
                        Spacer()
                        Text(one.eta.map { "ETA \($0.clock)" } ?? "Since \(one.at.clock)").font(.subheadline).monospacedDigit().foregroundStyle(.quiet).layoutPriority(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        let others = manning.others(isChief: isChief)
        if !others.isEmpty { Section(title: "Others") { ForEach(others, id: \.self) { Text($0) } } }
    }

    private func person(_ member: Member) -> some View {
        MemberName(member: member)
    }
}

private extension Manning {
    /// The website's words too.
    var title: String {
        switch state {
        case .manned: String(localized: "Manned")
        case .driverComing: String(localized: "Driver coming")
        case .couldBe: String(localized: "Could be manned")
        case .crewComing: String(localized: "Crew coming")
        }
    }

    var symbol: String {
        switch state {
        case .manned: "person.fill.checkmark"
        case .driverComing: "person.badge.clock.fill"
        case .couldBe: "person"
        case .crewComing: "person.2"
        }
    }

    /// Calm: it asks nothing of anyone.
    var color: Color {
        switch state {
        case .manned: .there
        case .driverComing: .primary
        case .couldBe, .crewComing: .quiet
        }
    }

    /// "3 crew · 1 coming", "1 driver on duty · 2 in the area".
    func counts(isChief: Bool) -> String {
        var said: [String] = []
        // (drivers, said to be: the crew is counted after them)
        if !isChief, state == .couldBe {
            if !by.isEmpty { said.append(by.count == 1 ? String(localized: "1 driver on duty") : String(localized: "\(by.count) drivers on duty")) }
            if inArea > 0 {
                said.append(!by.isEmpty ? String(localized: "\(inArea) in the area") : inArea == 1 ? String(localized: "1 driver in the area") : String(localized: "\(inArea) drivers in the area"))
            }
        }
        if crew > 0 { said.append(String(localized: "\(crew) crew")) }
        if crewOnTheWay > 0 { said.append(state == .crewComing ? String(localized: "\(crewOnTheWay), no driver yet") : String(localized: "\(crewOnTheWay) coming")) }
        return said.joined(separator: " · ")
    }

    func others(isChief: Bool) -> [String] {
        var said: [String] = []
        if crew > 0 { said.append(String(localized: "\(crew) crew on duty at the firehouse")) }
        if crewOnTheWay > 0 { said.append(String(localized: "\(crewOnTheWay) crew coming")) }
        if inArea > 0, !isChief {
            said.append(inArea == 1 ? String(localized: "1 driver in the area, not on duty") : String(localized: "\(inArea) drivers in the area, not on duty"))
        }
        return said
    }
}
