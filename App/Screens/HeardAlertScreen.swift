import SizeUpKit
import SwiftUI

/// One in the list of calls: above them while it may become one, below them afterwards. Never drawn as a call.
struct HeardAlertRow: View {
    let row: HeardAlerts.Row
    /// On the page of the call it is near.
    var isWithItsCall = false
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route

    var body: some View {
        let alert = row.alert
        Button { route.show(.heard(alert.id, nil)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: alert.isAirport ? "airplane" : "antenna.radiowaves.left.and.right").font(.title3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if alert.isDrill { Text("DRILL").font(.headline) }
                    Text(alert.title).font(.title3.weight(.semibold))
                    if !alert.about.isEmpty { Text(alert.about) }
                    if let end = alert.end(from: live.now()) { Text(end).font(.headline) }
                    if let near = alert.nearID, !isWithItsCall { Text(live.nearby(near)).font(.headline) }
                    Text("Since \(alert.since.day(from: live.now())) · \(alert.source)").foregroundStyle(.quiet)
                    if let unread = row.unread { NotUpdated(seconds: unread) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .frame(minHeight: 56)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens what was heard")
    }
}

/// On a call's page: what was heard near it, and isn't of it.
struct NearbyAlerts: View {
    let call: SizeUp.ID
    @Environment(LiveHub.self) private var live

    var body: some View {
        if !live.heardAlerts.near(call, at: .now).isEmpty {
            // (by the clock too: one grows old while nothing comes in)
            TimelineView(.periodic(from: .now, by: 10)) { _ in
                let rows = live.heardAlerts.near(call, at: .now)
                if !rows.isEmpty { Section(title: "Heard nearby") { ForEach(rows) { HeardAlertRow(row: $0, isWithItsCall: true) } } }
            }
        }
    }
}

/// Those of the last day, under everything else and folded.
struct EarlierAlerts: View {
    let rows: [HeardAlerts.Row]
    @State private var isOpen = false

    var body: some View {
        if !rows.isEmpty {
            SwiftUI.Section {
                Button { isOpen.toggle() } label: {
                    HStack {
                        Text("Airport and radio alerts, last 24 hours")
                        Spacer()
                        Text("\(rows.count)").monospacedDigit()
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down").accessibilityHidden(true)
                    }
                    .foregroundStyle(.quiet)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "expanded" : "collapsed")
                if isOpen { ForEach(rows) { HeardAlertRow(row: $0) } }
            }
        }
    }
}

/// How long nothing new was read of something that is shown as it was.
struct NotUpdated: View {
    let seconds: Int

    var body: some View {
        Label("Not updated for \(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))", systemImage: "wifi.slash")
            .font(.subheadline.bold()).foregroundStyle(Color.critical)
    }
}

/// What was heard or seen, the aircraft, the place, the radio since then, and how it ended. Until the hub has said any of
/// it, the words of the alert that was tapped.
struct HeardAlertScreen: View {
    /// As its alert goes by: the same as its own, or an alarm's.
    let named: PushAlert.ID
    let alert: PushAlert?
    @Environment(LiveHub.self) private var live
    @Environment(RadioPlayer.self) private var radio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    private var id: HeardAlert.ID { live.heardID(for: named) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let known = live.heardAlert(id) {
                        HeardHeading(alert: known)
                        if let detail = live.heardDetails[id] {
                            HeardFacts(detail: detail)
                            HeardRadio(detail: detail)
                        } else if live.heardFailure[id] == nil {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    } else if let alert {
                        AlertCard(alert: alert)
                    } else {
                        Text("No longer available").font(.headline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Banners(heard: id)
                    standing
                }
            }
            .navigationTitle("Alert").navigationBarTitleDisplayMode(.inline)
            .callDestination()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        // (all of the screen: its row isn't in sight beside it)
        .presentationDetents([.large])
        .task(id: phase == .active ? id : nil) { if phase == .active { await live.follow(heard: id) } }
        // (its pause button leaves with the screen)
        .onDisappear { if let playing = radio.current, live.heardDetails[id]?.radio.contains(where: { $0.id == playing.id }) == true { radio.stop() } }
    }

    /// Said once what is on screen isn't known to be so any more.
    private var standing: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            if let words = standing(at: live.now(tick.date)) { StaleWords(words: [words]) }
        }
    }

    private func standing(at now: Date) -> String? {
        let failure = live.heardFailure[id]
        guard let read = live.heardReadAt[id] else {
            // (the alert's own words stand for themselves, and a list that is read has the rest right)
            return live.heardAlert(id) == nil || failure == .notServed ? nil : failure.map { "\($0.title). This may be out of date." }
        }
        // (said over it already)
        if failure != nil, live.boardFailure == failure, live.boardAsOf?.clock == read.clock { return nil }
        // (listed no more: it stays as it was last known)
        if failure == .notServed { return "Last update \(read.day(from: now))" }
        if let failure { return "\(failure.title). Last update \(read.day(from: now))" }
        // (one whose radio is over is read no more: it stays as it was, and the list says when it changes)
        guard live.heardDetails[id]?.isRadioOpen == true, now.timeIntervalSince(read) > 15 else { return nil }
        return "Updating. Last update \(read.day(from: now))"
    }
}

private struct HeardHeading: View {
    let alert: HeardAlert
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if alert.isDrill { Text("DRILL").font(.headline) }
            Text(alert.title).font(.title2.bold()).foregroundStyle(alert.isOpen ? Color.emergency : .primary)
            if !alert.about.isEmpty { Text(alert.about).font(.title3.bold()).textSelection(.enabled) }
            if let end = alert.end(from: live.now()) { Text(end).font(.title3.bold()) }
            if let near = alert.nearID { Text(live.nearby(near)).font(.title3.bold()) }
            Text("Since \(alert.since.day(from: live.now())) · \(alert.source)").font(.title3).foregroundStyle(.quiet)
        }
        .accessibilityElement(children: .combine)
        if let call = alert.callID ?? alert.nearID {
            Button { route.go(toCall: call) } label: { Text(alert.callID == nil ? "Open the call nearby" : "Open the call").frame(maxWidth: .infinity, minHeight: 48) }
                .buttonStyle(.borderedProminent).font(.title3.bold())
        }
    }
}

private struct HeardFacts: View {
    let detail: HeardDetail
    @Environment(LiveHub.self) private var live

    var body: some View {
        if !detail.aircraft.isEmpty {
            Section(title: "Aircraft") {
                ForEach(detail.aircraft, id: \.self) { one in
                    VStack(alignment: .leading, spacing: 2) {
                        if !one.name.isEmpty { Text(one.name).font(.title3.bold()).textSelection(.enabled) }
                        if !one.whereabouts.isEmpty { Text(one.whereabouts).font(.title3) }
                        let sure = [one.match, one.asOf.map { String(localized: "as of \($0.day(from: live.now()))") } ?? ""].filter { !$0.isEmpty }
                        if !sure.isEmpty { Text(sure.joined(separator: " · ")).foregroundStyle(.quiet) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        if !detail.place.isEmpty || detail.point != nil {
            Section(title: "Place") {
                VStack(alignment: .leading, spacing: 2) {
                    if !detail.place.isEmpty { Text(detail.place).font(.title3.bold()).textSelection(.enabled) }
                    if detail.isPlaceApproximate { Text("Approximate").foregroundStyle(.quiet) }
                }
                .accessibilityElement(children: .combine)
                // (an area, never a pin: that would say more than was heard)
                if let point = detail.point {
                    SiteMap(look: .init(point: point, zoom: 14), outline: [detail.ring], showsAll: true).frame(height: 200).clipShape(.rect(cornerRadius: 12))
                }
            }
        }
        if !detail.facts.isEmpty {
            Section(title: "Details") {
                ForEach(detail.facts, id: \.self) { fact in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fact.label).font(.subheadline).foregroundStyle(.quiet)
                        Text(fact.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// Where its radio is now, what came after, and what raised it: each the latest first, with the call page's own lines.
private struct HeardRadio: View {
    let detail: HeardDetail
    @Environment(Listener.self) private var listener

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if detail.following != nil || detail.moved != nil {
                Section(title: detail.following != nil && detail.isRadioOpen ? "Radio now" : "Radio") {
                    if let following = detail.following { Text(following.channel).font(.title3.bold()) }
                    if let moved = detail.moved {
                        Text(moved.channel == detail.following?.channel ? "Moved there at \(moved.at.clock)" : "Moved to \(moved.channel) at \(moved.at.clock)")
                    }
                    if let key = detail.liveKey, listener.canHear(key) { listen(key) }
                }
            }
            if !detail.after.isEmpty {
                RadioLines(title: "Since then", lines: detail.after, all: detail.radio)
                if detail.isRadioCut { Text("Older ones aren't listed.").foregroundStyle(.quiet) }
            } else if detail.isRadioOpen, !detail.radio.isEmpty {
                Section(title: "Since then") { Text("Nothing yet").foregroundStyle(.quiet) }
            }
            if !detail.heard.isEmpty { RadioLines(title: "What raised the alert", lines: detail.heard, all: detail.radio) }
            if detail.radio.contains(where: { !$0.words.isEmpty }) { TranscriptNote() }
        }
        .modifier(RadioUpkeep(lines: detail.radio))
        // (the channels may be from before the hub had this one)
        .task(id: detail.liveKey) { if detail.liveKey != nil { await listener.look() } }
    }

    private func listen(_ channel: String) -> some View {
        let isOn = listener.isOn && listener.picked.contains(channel)
        return Button { if isOn { listener.stop() } else { listener.listen(only: channel) } } label: {
            Label(isOn ? "Stop listening" : "Listen live", systemImage: isOn ? "stop.fill" : "dot.radiowaves.left.and.right")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered).tint(.primary)
        .accessibilityAddTraits(.startsMediaSession)
    }
}

private extension HeardAlert {
    /// "Aircraft landed · 14:13".
    func end(from now: Date) -> String? {
        isOpen || ending.isEmpty ? nil : [ending, ended?.day(from: now) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private extension LiveHub {
    /// Which of our calls something is near.
    func nearby(_ call: SizeUp.ID) -> String {
        let address = listed(call)?.address ?? ""
        return address.isEmpty ? String(localized: "Near one of our calls") : String(localized: "Near our call at \(address)")
    }
}
