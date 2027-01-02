import SizeUpKit
import SwiftUI

extension EnvironmentValues {
    /// In the tabs, not in anything that slid up over them. Set on the tabs, in one place.
    @Entry var isOnTabs = false
}

/// Over every screen: a mayday first, then a lost connection, then what the person said that didn't go out.
struct Banners: View {
    /// The call on screen; nil for the list.
    var call: SizeUp.ID?
    /// A page itself: the calls, the units, the duty roster, a call. Only there is the radio's bar, so that whatever
    /// else shows these has none without saying anything.
    var isPage = false
    /// Over a document that fills the screen: what leads somewhere first puts it away.
    var isOverDocument = false
    /// The one on screen that says the same as an alarm: that alarm isn't said twice.
    var heard: HeardAlert.ID?
    /// The page says "Updating" itself, where that moves nothing.
    var isUpdatingElsewhere = false
    @Environment(LiveHub.self) private var live
    @Environment(\.isOnTabs) private var isOnTabs
    /// This many alarms are written out.
    private static let most = 2

    /// The alarms said over the list of calls.
    static func shown(of alarms: [Alarm]) -> Set<Alarm.ID> { Set(alarms.filter(\.isUrgent).prefix(most).map(\.id)) }

    @Environment(Route.self) private var route
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        let own = heard.flatMap { live.heardAlert($0)?.alarmID }
        let urgent = live.alarms.filter { $0.isUrgent && $0.id != own }
        VStack(spacing: 0) {
            ForEach(urgent.prefix(Self.most)) { AlarmBanner(alarm: $0, isOnItsCall: $0.callID == call, isOverDocument: isOverDocument) }
            if urgent.count > Self.most {
                Button { route.out { route.sheet = .emergencies } } label: {
                    Label("\(urgent.count - Self.most) more", systemImage: "chevron.down").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44).background(Color.critical, ignoresSafeAreaEdges: [])
                }
                .buttonStyle(.plain)
            }
            if !isOverDocument { DispatchingBar() }
            // (a call opened inside a slide-up is over the pages too)
            if isPage && isOnTabs { ListenBar() }
            // (only on the way there is nothing to do: the call's page says it in a line)
            if !sharer.share.isShownOnTheWay { RigBanner() }
            StaleBanner(call: call, part: isUpdatingElsewhere ? .failures : .all)
            UnsentBanner(call: call)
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

    private var raised: Set<Alarm.ID> { live.urgent }
}

/// Others decide by what the hub has: the person must know that it hasn't theirs, wherever they went in the app.
private struct UnsentBanner: View {
    let call: SizeUp.ID?
    @Environment(Crew.self) private var crew
    @Environment(LiveHub.self) private var live

    var body: some View {
        if crew.isStuck {
            // (an acknowledgement says it on its own row)
            ForEach(crew.allUnsent.filter { if case .notice = $0 { false } else { true } }, id: \.self) { subject in
                line("\(name(subject)) not sent yet. It goes when you have signal. If it's urgent, tell them another way.").accessibilityElement(children: .combine)
            }
        }
        ForEach(crew.lost.sorted { name($0) < name($1) }, id: \.self) { subject in
            Button { crew.seen(subject) } label: {
                HStack { line(words(subject)); Image(systemName: "xmark").accessibilityHidden(true).padding(.trailing) }
                    .background(Color.stale, ignoresSafeAreaEdges: []).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.black)
            .accessibilityHint("Closes this message")
        }
    }

    private func line(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.black)
            .padding(.horizontal).padding(.vertical, 10).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Color.stale, ignoresSafeAreaEdges: [])
    }

    private func words(_ subject: Statement.Subject) -> String {
        guard case .notice(let id) = subject else { return "\(name(subject)) wasn't recorded. Tell them another way." }
        let which = id == call ? "this" : live.listed(id)?.address ?? "it"
        return crew.wasClosed(subject) ? "Not acknowledged: \(which) is closed." : "Not acknowledged: \(which) is a call now. Answer it."
    }

    private func name(_ subject: Statement.Subject) -> String {
        switch subject {
        case .duty: "Your duty change"
        case .notice: "Your acknowledgement"
        case .call(let id): id == call ? "Your answer" : live.listed(id).map { "Your answer for \($0.address)" } ?? "Your answer for a call"
        }
    }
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
    let isOverDocument: Bool
    @Environment(Route.self) private var route
    @Environment(LiveHub.self) private var live

    var body: some View {
        Group {
            if let call = alarm.callID, isOverDocument {
                Button { route.go(toCall: call) } label: { HStack { facts; Image(systemName: "chevron.right").accessibilityHidden(true) }.padded }.buttonStyle(.plain)
            } else if let call = alarm.callID, !isOnItsCall {
                NavigationLink(value: call) { HStack { facts; Image(systemName: "chevron.right").accessibilityHidden(true) }.padded }.buttonStyle(.plain)
            } else if alarm.callID == nil, let heard = live.heardAlert(of: alarm) {
                Button { route.show(.heard(heard.id, nil)) } label: { HStack { facts; Image(systemName: "chevron.right").accessibilityHidden(true) }.padded }.buttonStyle(.plain)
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
            // (never confirmed, and over: what the hub says of why, which may be no person)
            case .cleared(let why) where alarm.isUnconfirmed: Text(why.isEmpty ? "Ended, not confirmed" : "Ended, not confirmed: \(why)").foregroundStyle(.quiet)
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
