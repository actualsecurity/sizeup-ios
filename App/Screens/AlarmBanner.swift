import SizeUpKit
import SwiftUI

/// Over every screen: a mayday first, then a lost connection.
struct Banners: View {
    /// The call on screen; nil for the list.
    var call: SizeUp.ID?
    @Environment(LiveHub.self) private var live

    @Environment(Route.self) private var route

    var body: some View {
        let urgent = live.alarms.filter(\.isUrgent)
        VStack(spacing: 0) {
            ForEach(urgent.prefix(2)) { AlarmBanner(alarm: $0, isOnItsCall: $0.callID == call) }
            if urgent.count > 2 {
                Button { route.sheet = .emergencies } label: {
                    Label("\(urgent.count - 2) more", systemImage: "chevron.down").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44).background(Color.critical, ignoresSafeAreaEdges: [])
                }
                .buttonStyle(.plain)
            }
            StaleBanner(call: call)
        }
        // They don't scroll away: at the largest sizes they would leave no room for the call itself.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.warning, trigger: raised) { $1.subtracting($0).isEmpty == false }
        .onChange(of: raised) { old, new in
            guard let first = urgent.first(where: { new.subtracting(old).contains($0.id) }) else { return }
            var words = AttributedString("\(first.headline). \(first.words)")
            words.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(words).post()
        }
    }

    private var raised: Set<Alarm.ID> { Set(live.alarms.filter { $0.isUrgent && $0.stage == .raised }.map(\.id)) }
}

struct EmergenciesScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(live.alarms) { AlarmRow(alarm: $0) }
                .navigationTitle("Emergencies").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }
}

private struct AlarmBanner: View {
    let alarm: Alarm
    let isOnItsCall: Bool

    var body: some View {
        Group {
            if let call = alarm.callID, !isOnItsCall {
                NavigationLink(value: call) { HStack { facts; Image(systemName: "chevron.right").accessibilityHidden(true) }.padded }.buttonStyle(.plain)
            } else {
                facts.padded
            }
        }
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
            // (once seen, it takes less of the screen: it can stay for the whole call)
            if !alarm.quoted.isEmpty, alarm.stage == .raised { Text(alarm.quoted).font(.subheadline).lineLimit(2) }
            if alarm.kind == .aircraft { Text("Public aircraft data, not official").font(.subheadline.italic()) }
            if case .acknowledged(let person) = alarm.stage {
                Text(person.isEmpty ? "Acknowledged. No all clear yet." : "Acknowledged by \(person). No all clear yet.").font(.subheadline.italic())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// Padded inside a link, so all of it can be tapped.
    var padded: some View { padding(.horizontal).padding(.vertical, 10).foregroundStyle(.white).contentShape(.rect) }
}

/// One in a list: someone else's, one that is over, or all of them.
struct AlarmRow: View {
    let alarm: Alarm

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(alarm.headline).font(.headline)
                Spacer()
                if let at = alarm.at { Text(at.clock).monospacedDigit().foregroundStyle(.quiet) }
            }
            if !alarm.quoted.isEmpty { Text(alarm.quoted).font(.subheadline) }
            if alarm.kind == .aircraft { Text("Public aircraft data, not official").font(.subheadline.italic()) }
            switch alarm.stage {
            case .raised: EmptyView()
            case .acknowledged(let person): Text(person.isEmpty ? "Acknowledged" : "Acknowledged by \(person)").foregroundStyle(.quiet)
            case .cleared(let person): Text(person.isEmpty ? "All clear" : "All clear by \(person)").foregroundStyle(.quiet)
            case .ended: Text("Ended").foregroundStyle(.quiet)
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

    /// What was heard, in quotes; an aircraft's facts as they are.
    var quoted: String { words.isEmpty || kind == .aircraft ? words : "“\(words)”" }
}
