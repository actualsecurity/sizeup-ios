import SizeUpKit
import SwiftUI

/// What is known of the building: the department's name and notes, then the county's records of how high, how old,
/// what it's used for.
struct BuildingSection: View {
    let building: Known<Building>

    var body: some View {
        Section(title: "Building") {
            switch building {
            case .notKnown: Text("Not known for this place").foregroundStyle(.quiet)
            case .unread: Text("Couldn't read the building's records. Trying again.").foregroundStyle(.quiet)
            case .known(let building): Records(building: building)
            }
        }
    }
}

extension Building {
    /// "3 floors", when the department has counted them.
    var floorWords: String? { floors.map { $0 == 1 ? String(localized: "1 floor") : String(localized: "\($0) floors") } }
}

private struct Records: View {
    let building: Building

    var body: some View {
        if !building.name.isEmpty { Text(building.name).font(.headline) }
        if !building.notes.isEmpty { Text(building.notes).textSelection(.enabled) }
        if building.mayBeAnother {
            Label("Nearest building. May not be this address.", systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
        }
        if let feet = building.heightFeet {
            Line(name: "Height", value: ["\(feet) ft", building.floorWords].compactMap(\.self).joined(separator: " · "),
                 note: building.heightAsOf.isEmpty ? "Date not known" : "Measured \(building.heightAsOf)")
        } else if let floors = building.floors {
            Line(name: "Floors", value: String(floors))
        }
        if let use = building.use { Line(name: "Use", value: use) }
        if !building.style.isEmpty { Line(name: "Style", value: building.style) }
        if let year = building.yearBuilt { Line(name: "Built", value: String(year)) }
        if let area = building.lotLivingSquareFeet { Line(name: "Living area", value: "\(area.formatted()) sq ft", note: "Whole lot") }
        if !heating.isEmpty { Line(name: "Heat", value: heating) }
        if !building.hasRecord { Text("Use, age and size not known").foregroundStyle(.quiet) }
        if !building.recordAsOf.isEmpty {
            Text("Tax record: \(building.recordAsOf)").font(.footnote).foregroundStyle(.quiet)
        }
    }

    private var heating: String { [building.fuel, building.heat].filter { !$0.isEmpty }.joined(separator: " · ") }
}

/// A name and its value on one line, or one over the other when the text is too large for that.
private struct Line: View {
    let name: LocalizedStringKey
    let value: String
    var note: LocalizedStringKey?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: 12); answer(.trailing) }
            VStack(alignment: .leading, spacing: 1) { title; answer(.leading) }
        }
        .accessibilityElement(children: .combine)
    }

    private var title: some View { Text(name).foregroundStyle(.quiet) }

    private func answer(_ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 1) {
            Text(value).font(.headline)
            if let note { Text(note).font(.footnote).foregroundStyle(.quiet) }
        }
    }
}
