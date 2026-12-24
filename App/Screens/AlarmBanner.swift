import SizeUpKit
import SwiftUI

/// Over every screen: a mayday first, then a lost connection.
struct Banners: View {
    /// The call on screen; nil for the list.
    var call: SizeUp.ID?
    @Environment(LiveHub.self) private var live

    var body: some View {
        let urgent = live.alarms.filter(\.isUrgent)
        VStack(spacing: 0) {
            ForEach(urgent.prefix(2)) { AlarmBanner(alarm: $0, isOnItsCall: $0.callID == call) }
            if urgent.count > 2 {
                Text("\(urgent.count - 2) more").font(.subheadline.bold()).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(6).background(Color.critical, ignoresSafeAreaEdges: [])
            }
            StaleBanner(call: call)
        }
    }
}

private struct AlarmBanner: View {
    let alarm: Alarm
    let isOnItsCall: Bool

    var body: some View {
        Group {
            if let call = alarm.callID, !isOnItsCall {
                NavigationLink(value: call) { HStack { facts; Image(systemName: "chevron.right").accessibilityHidden(true) } }.buttonStyle(.plain)
            } else {
                facts
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(alarm.isDrill ? Color.drill : .critical, ignoresSafeAreaEdges: [])
        .overlay(alignment: .bottom) { Divider().overlay(.white) }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text(alarm.headline).font(.title3.bold())
                Spacer(minLength: 0)
                if let at = alarm.at { Text(at.clock).font(.headline).monospacedDigit() }
            }
            if !alarm.words.isEmpty { Text("“\(alarm.words)”").font(.subheadline).lineLimit(2) }
            if case .acknowledged(let person) = alarm.stage {
                Text(person.isEmpty ? "Acknowledged. No all clear yet." : "Acknowledged by \(person). No all clear yet.").font(.subheadline.italic())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Someone else's emergency button, or one that is over.
struct NoticeRow: View {
    let alarm: Alarm

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(alarm.headline).font(.headline)
                Spacer()
                if let at = alarm.at { Text(at.clock).monospacedDigit().foregroundStyle(.secondary) }
            }
            if !alarm.words.isEmpty { Text("“\(alarm.words)”").font(.subheadline) }
            if case .cleared(let person) = alarm.stage {
                Text(person.isEmpty ? "All clear" : "All clear by \(person)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension Alarm {
    /// "Mayday · E64 P1 · FG1", "DRILL · Emergency button · …".
    var headline: String {
        [isDrill ? "DRILL" : "", what, who, channel].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
