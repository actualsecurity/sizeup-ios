import SizeUpKit
import SwiftUI

/// Where the water is: the least hose first, then the ones not to go to.
struct WaterSection: View {
    /// nil: not answered yet.
    let water: Known<Water>?
    /// When they were last read, if that hasn't worked since.
    let oldSince: Date?

    var body: some View {
        Section(title: "Hydrants") {
            switch water {
            case nil: ProgressView()
            case .notKnown: Text("No hydrant data for this place").foregroundStyle(.secondary)
            case .unread: Text("Couldn't read the hydrants. Trying again.").foregroundStyle(.secondary)
            case .known(let water):
                if let oldSince {
                    Label("As of \(oldSince.clock). Couldn't update since.", systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
                }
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
            Image(systemName: hydrant.status.hasNoWater ? "xmark.circle.fill" : hydrant.status.isDoubtful ? "exclamationmark.triangle.fill" : "circle.fill")
                .foregroundStyle(hydrant.color)
                .overlay { if !hydrant.isTested, !hydrant.status.hasNoWater, !hydrant.status.isDoubtful { Circle().strokeBorder(.primary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])) } }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(hydrant.name).font(.headline).strikethrough(hydrant.status.hasNoWater)
                if let warning = hydrant.warning {
                    Text(warning).font(.subheadline.bold()).foregroundStyle(hydrant.status.hasNoWater ? Color.emergency : .primary)
                }
                if !hydrant.facts.isEmpty { Text(hydrant.facts).font(.subheadline).foregroundStyle(.secondary) }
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

    /// On the map: "210 ft A", "330 ft C?", "⚠ 400 ft B", "✕".
    var mark: String {
        if status.hasNoWater { return "✕" }
        let rated: String? = switch grade { case .tested(let name): name; case .assumed(let name): "\(name)?"; case .notKnown: nil }
        return [status.isDoubtful ? "⚠\u{FE0E}" : nil, lay.map { "\($0.feet) ft" } ?? "no route", rated].compactMap(\.self).joined(separator: " ")
    }

    /// What is wrong with it, if anything: "OUT OF SERVICE", "Restricted".
    var warning: String? {
        switch status {
        case .outOfService: "OUT OF SERVICE"
        case .dry: "DRY"
        case .restricted: "Restricted"
        case .other(let code): code.replacingOccurrences(of: "_", with: " ").capitalized
        case .inService, .notKnown: nil
        }
    }

    /// "1,250 gpm · Class A", "Not tested · assumed Class C", "Status not known · assumed Class C".
    var facts: String {
        if status.hasNoWater { return "" }
        let flow = gallonsPerMinute.map { "\($0.formatted()) gpm" }
        let unsure = status == .notKnown ? "Status not known" : isTested ? nil : "Not tested"
        let rated: String? = switch grade {
        case .tested(let name): "Class \(name)"
        case .assumed(let name): "assumed Class \(name)"
        case .notKnown: nil
        }
        return [unsure, flow, rated].compactMap(\.self).joined(separator: " · ")
    }

    var spoken: String {
        let far = lay.map { "\($0.feet) feet of hose" } ?? "\(straightFeet) feet in a straight line, hose length not known"
        return "Hydrant \(number). " + [warning, facts, far].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ". ")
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
