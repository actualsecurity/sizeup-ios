import SizeUpKit
import SwiftUI

/// What the county knows of the building: how high, how old, what it's used for.
struct BuildingSection: View {
    let building: Known<Building>

    var body: some View {
        Section(title: "Building") {
            switch building {
            case .notKnown: Text("No county record here").foregroundStyle(.secondary)
            case .unread: Text("Couldn't read the building's records. Trying again.").foregroundStyle(.secondary)
            case .known(let building): Records(building: building)
            }
        }
    }
}

private struct Records: View {
    let building: Building

    var body: some View {
        if !building.isAtCall {
            Label("Nearest building. May not be this address.", systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
        }
        if let feet = building.heightFeet {
            Line(name: "Height", value: "\(feet) ft", note: building.heightAsOf.isEmpty ? "Date not known" : "Measured \(building.heightAsOf)")
        }
        if let use = building.use { Line(name: "Use", value: use) }
        if !building.style.isEmpty { Line(name: "Style", value: building.style) }
        if let year = building.yearBuilt { Line(name: "Built", value: String(year)) }
        if let area = building.lotLivingSquareFeet { Line(name: "Living area", value: "\(area.formatted()) sq ft", note: "Whole lot") }
        if !heating.isEmpty { Line(name: "Heat", value: heating) }
        if !building.hasRecord {
            Text("No tax record for this building").foregroundStyle(.secondary)
        } else if !building.recordAsOf.isEmpty {
            Text("Tax record: \(building.recordAsOf)").font(.footnote).foregroundStyle(.secondary)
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

    private var title: some View { Text(name).foregroundStyle(.secondary) }

    private func answer(_ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 1) {
            Text(value).font(.headline)
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}
