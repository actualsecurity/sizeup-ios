import SizeUpKit
import SwiftUI

/// The department's earlier calls at the building: how often, then the last few.
struct HistorySection: View {
    let history: Known<History>

    var body: some View {
        Section(title: "Earlier calls here") {
            switch history {
            case .notKnown: Text("Not known for this place").foregroundStyle(.secondary)
            case .unread: Text("Couldn't read the earlier calls. Trying again.").foregroundStyle(.secondary)
            case .known(let history):
                if history.total == 0 { Text("None on record") } else { Summary(history: history) }
                ForEach(history.recent) { Row(call: $0) }
            }
        }
    }
}

private struct Summary: View {
    let history: History

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(history.total) in all · \(history.pastYear) in the past year").font(.headline)
            if history.pastYear > 0 {
                Text(history.pastYearByKind.map { "\($0.kind) \($0.calls)" }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            }
            if history.pastYearFalseAlarms > 0 { Text("False alarms in the past year: \(history.pastYearFalseAlarms)").font(.subheadline) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct Row: View {
    let call: PastCall

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text([call.kind, call.detail].filter { !$0.isEmpty }.joined(separator: " · ")).font(.body.weight(.semibold))
            Text(facts).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// "Nov 30, 2025 · False · E61"
    private var facts: String {
        [call.created.formatted(.dateTime.month(.abbreviated).day().year()), call.isOpen ? "Open" : call.outcome, call.units.joined(separator: " ")]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
