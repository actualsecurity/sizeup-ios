import SizeUpKit
import SwiftUI

/// Where the water is: the least hose first, then the ones not to go to.
struct WaterSection: View {
    /// nil: not answered yet.
    let water: Known<Water>?

    var body: some View {
        Section(title: "Hydrants") {
            switch water {
            case nil: ProgressView()
            case .notKnown: Text("No hydrant data for this place").foregroundStyle(.secondary)
            case .unread: Text("Couldn't read the hydrants. Trying again.").foregroundStyle(.secondary)
            case .known(let water):
                // (the hub sends the nearest few, so "none of these" is all that can be said when they are all out)
                if water.usable.isEmpty { Text(water.unusable.isEmpty ? "None within 980 ft" : "None of the nearest gives water").font(.headline) }
                ForEach(water.usable) { HydrantRow(hydrant: $0) }
                ForEach(water.unusable) { HydrantRow(hydrant: $0) }
                if water.usable.contains(where: { $0.lay != nil }) { Text("Hose is estimated along the streets.").font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct HydrantRow: View {
    let hydrant: Hydrant

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: hydrant.status.hasNoWater ? "xmark.circle.fill" : "circle.fill")
                .foregroundStyle(hydrant.color)
                .overlay { if !hydrant.isTested, !hydrant.status.hasNoWater { Circle().strokeBorder(.primary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])) } }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(hydrant.name).font(.headline).strikethrough(hydrant.status.hasNoWater)
                Text(hydrant.facts).font(.subheadline)
                    .foregroundStyle(hydrant.status.hasNoWater ? Color.emergency : .secondary)
                    .fontWeight(hydrant.status.hasNoWater ? .bold : .regular)
            }
            Spacer(minLength: 0)
            if let lay = hydrant.lay {
                Text("\(lay.feet) ft").font(.title3.weight(hydrant.status.hasNoWater ? .regular : .semibold)).monospacedDigit()
                    .foregroundStyle(hydrant.status.hasNoWater ? .secondary : .primary)
            } else {
                VStack(alignment: .trailing) {
                    Text("\(hydrant.straightFeet) ft").monospacedDigit()
                    Text("straight line").font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hydrant.spoken)
    }
}

extension Hydrant {
    var name: String { number.isEmpty ? "Hydrant" : number }

    var isTested: Bool { if case .tested = grade { true } else { false } }

    /// "1,250 gpm · Class A", "Not tested · assumed Class C", "OUT OF SERVICE".
    var facts: String {
        let state: String? = switch status {
        case .outOfService: "OUT OF SERVICE"
        case .dry: "DRY"
        case .restricted: "Restricted"
        case .other(let code): code
        case .notKnown: isTested ? "Status not known" : nil         // (said by "Not tested", as most of the county's are)
        case .inService: nil
        }
        if status.hasNoWater { return state ?? "" }
        let flow = gallonsPerMinute.map { "\($0.formatted()) gpm" }
        let rated = switch grade {
        case .tested(let name): "Class \(name)"
        case .assumed(let name): "Not tested · assumed Class \(name)"
        case .notKnown: "Not tested"
        }
        return [state, flow, rated].compactMap(\.self).joined(separator: " · ")
    }

    var spoken: String {
        let far = lay.map { "\($0.feet) feet of hose" } ?? "\(straightFeet) feet in a straight line, hose length not known"
        return "Hydrant \(number). \(facts). \(far)."
    }

    /// Its caps by class (NFPA 291); grey when the class is not known.
    var color: Color {
        if status.hasNoWater { return .emergency }
        let name = switch grade { case .tested(let name), .assumed(let name): name; case .notKnown: "" }
        return switch name {
        case "AA": Color(red: 0.35, green: 0.70, blue: 0.95)
        case "A": Color(red: 0.16, green: 0.62, blue: 0.30)
        case "B": Color(red: 0.95, green: 0.55, blue: 0.10)
        case "C": Color(red: 0.84, green: 0.16, blue: 0.16)
        default: .gray
        }
    }
}
