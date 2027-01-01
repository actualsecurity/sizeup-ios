import SizeUpKit
import SwiftUI

/// The road closures and notices in force now, with what was checked for them.
struct MapRoadsList: View {
    @Environment(MapData.self) private var data
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            // (by the clock: what has ended leaves the list)
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                List {
                    if let roads = data.objects.roadsShown {
                        SwiftUI.Section {
                            if let warning = roads.warning { Label(warning, systemImage: "exclamationmark.triangle.fill").font(.headline) }
                            // (never "none": only what is listed, beside what was checked)
                            if roads.drawn.isEmpty, roads.alsoClosed.isEmpty, roads.alsoAffected.isEmpty { Text("None listed") }
                            if let age = roads.age { Text(age) }
                            if let coverage = roads.coverage { Text(coverage) }
                        }
                        list("On the map", roads.drawn, age: roads.age)
                        list("Also closed", roads.alsoClosed, age: roads.age)
                        list("Also affected", roads.alsoAffected, age: roads.age)
                        notices(roads.notices + roads.unplacedNotices)
                        sources(roads.sources)
                    } else {
                        Text("Road closures not available")
                    }
                }
            }
            .navigationTitle("Road closures")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        // (an alert that brings a call: nothing stays over it)
        .onChange(of: route.arrivals) { dismiss() }
    }

    @ViewBuilder private func list(_ title: LocalizedStringKey, _ roads: [MapRoads.Road], age: String?) -> some View {
        if !roads.isEmpty {
            SwiftUI.Section(title) { ForEach(roads) { RoadLines(road: $0, age: age) } }
        }
    }

    @ViewBuilder private func notices(_ notices: [MapRoads.Notice]) -> some View {
        if !notices.isEmpty {
            SwiftUI.Section("Notices") {
                ForEach(notices) { notice in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.title).font(.headline)
                        Text(notice.address)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder private func sources(_ sources: [MapRoads.Source]) -> some View {
        if !sources.isEmpty {
            SwiftUI.Section("Checked") {
                ForEach(sources) { source in
                    LabeledContent(source.name) {
                        if !source.isCurrent {
                            Text("Not read")
                        } else if let at = source.checkedAt {
                            Text(at.clock)
                        }
                    }
                }
            }
        }
    }
}

/// One street, on its card and in the list. Only a full closure is worded as closed.
struct RoadLines: View {
    let road: MapRoads.Road
    /// How old the list is, if it isn't current.
    var age: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(road.road).font(.headline)
            if road.isClosed { Text("Closed").font(.headline) }
            Text(road.text)
            let cross = [road.crossFrom, road.crossTo].filter { !$0.isEmpty }.joined(separator: " – ")
            if !cross.isEmpty { Text(cross).foregroundStyle(.quiet) }
            if let until = road.until { Text("Until \(until.dayAndClock)").foregroundStyle(.quiet) }
            if let age { Text(age).foregroundStyle(.quiet) }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Date {
    /// "15:16" today, "Jan 3, 15:16" another day.
    var dayAndClock: String {
        Calendar.current.isDateInToday(self) ? clock : "\(formatted(.dateTime.month(.abbreviated).day())), \(clock)"
    }
}

extension MapRoads.Shown {
    /// "As of 14:05", or that it is a saved copy; nil while it is current.
    var age: String? {
        isSavedCopy ? String(localized: "Saved copy") : since.map { String(localized: "As of \($0.dayAndClock)") }
    }
}
