import SizeUpKit
import SwiftUI

/// Whether alerts will wake this phone, and how to make them.
struct AlertSettingsScreen: View {
    @Environment(SiteAdditions.self) private var additions
    private var unsent: Int { additions.unsent }
    @Environment(Alerts.self) private var alerts
    @Environment(AlertLine.self) private var line
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var isTestSent = false
    @Environment(Account.self) private var account
    @State private var isSigningOut = false
    @Environment(OwnProfile.self) private var own

    var body: some View {
        NavigationStack {
            List {
                if let permission = alerts.permission {
                    SwiftUI.Section {
                        standing(permission)
                        // (below it, only what has to be put right)
                        if permission.isOn {
                            if !permission.hasSound { Fact(isGood: false, text: "Alerts make no sound") }
                            if !permission.isShown { Fact(isGood: false, text: "Some alerts don't show on the screen") }
                            if permission.isSummarized { Fact(isGood: false, text: "Scheduled Summary delays some alerts") }
                            if !permission.isCritical, !permission.isTimeSensitive { Fact(isGood: false, text: "A Focus silences alerts") }
                            loudness(permission)
                        }
                        if permission.isUnasked {
                            Button(permission.isOn ? "Turn on critical alerts" : "Turn on alerts") { Task { await alerts.ask() } }.bold()
                        } else {
                            // (straight to this app's own page in iOS Settings)
                            Button("Notification settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }.bold(!permission.isGood)
                        }
                    }
                    if let standing = line.standing { AlertChoicesSection(standing: standing, canSoundMuted: permission.isCritical && standing.sendsCritical) }
                    if permission.isOn {
                        if line.isRegistered, line.mayTest { RealTestSection(isCritical: permission.isCritical) } else { soundTest }
                    }
                }
                if alerts.isRefreshOff {
                    SwiftUI.Section {
                        Fact(isGood: false, text: "Background App Refresh is off")
                        Text("Calls on the lock screen won't update.")
                        Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.bold()
                    }
                }
                RigSettingsSection()
                CompanySection()
                if account.canSignOut {
                    SwiftUI.Section { Button("Sign out") { isSigningOut = true } }
                }
            }
            .confirmationDialog("Sign out of Sizeup?", isPresented: $isSigningOut, titleVisibility: .visible) {
                Button(unsent == 0 ? "Sign out" : "Sign out and delete", role: .destructive) {
                    additions.forget()
                    Task { await account.signOut() }
                }
            } message: {
                Text((unsent == 0 ? "" : "\(unsent == 1 ? "1 thing you added isn't" : "\(unsent) things you added aren't") sent yet. Signing out deletes \(unsent == 1 ? "it" : "them"). ")
                     + "This phone gets no calls or alerts until you sign in again.")
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .task { await line.readRole() }
            .task { await own.read() }
            .navigationTitle("Alerts").navigationBarTitleDisplayMode(.inline)
            .callDestination()
            .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }

    /// The one thing they came to know: whether a call will alert this phone.
    @ViewBuilder private func standing(_ permission: Alerts.Permission) -> some View {
        if !permission.isOn {
            Fact(isGood: false, text: "Alerts are off on this phone")
        } else if line.isNotServed {
            EmptyView()
        } else if line.isBroken {
            Fact(isGood: false, text: "This phone won't get call alerts")
            Text(line.failure == .notAllowed ? "Ask a Sizeup admin." : "Sign out and in again. If that doesn't help, ask a Sizeup admin.")
        } else if line.isRegistered, let choices = line.standing?.choices {
            let off = [AlertChoices.Kind.dispatch, .prealert, .emergency].filter { choices[$0] == .off }
            if !off.contains(.dispatch) { Fact(isGood: true, text: "This phone gets call alerts") }
            if !off.isEmpty { Fact(isGood: false, text: "You turned off alerts for \(off.map(\.words).formatted(.list(type: .and)))") }
        } else if line.failure != nil {
            Fact(isGood: false, text: "Can't set up call alerts right now")
            Text("Trying again.")
        } else {
            HStack { ProgressView(); Text("Setting up call alerts").font(.headline) }
        }
    }

    /// Said to be loud only when the phone, the hub and the person's own choices all allow it.
    @ViewBuilder private func loudness(_ permission: Alerts.Permission) -> some View {
        if permission.isCritical, line.isRegistered, !line.isBroken, !line.isNotServed, let standing = line.standing, standing.sendsCritical {
            let kinds = [AlertChoices.Kind.dispatch, .emergency].filter { standing.choices[$0] != .off }
            if !kinds.isEmpty, kinds.allSatisfy({ standing.choices[$0] == .critical }) {
                Fact(isGood: true, text: "Emergencies sound on a muted phone")
            }
        }
    }

    private var soundTest: some View {
        SwiftUI.Section {
            Button(isTestSent ? "Lock the phone now" : "Test the sound in 5 seconds") {
                isTestSent = true
                Task {
                    await alerts.test()
                    try? await Task.sleep(for: .seconds(8))
                    isTestSent = false
                }
            }
            .disabled(isTestSent)
        }
    }

    private struct Fact: View {
        let isGood: Bool
        let text: LocalizedStringKey

        var body: some View {
            Label { Text(text).font(.headline) } icon: {
                Image(systemName: isGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(isGood ? Color.good : .critical)
            }
        }
    }
}

private extension Alerts.Permission {
    var isGood: Bool { isOn && hasSound && isShown && !isSummarized && isTimeSensitive && (isCritical || !Alerts.mayBeCritical) }
}

/// An alert in its own words: one with no call to open yet, or whose call can't be read.
struct AlertCard: View {
    let alert: PushAlert
    @Environment(LiveHub.self) private var live

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            VStack(alignment: .leading, spacing: 6) {
                if alert.isTest || alert.isDrill { Text(alert.isTest ? "TEST" : "DRILL").font(.headline) }
                Text(alert.title).font(.title2.bold()).foregroundStyle(Color.emergency)
                Text(alert.body).font(.title.bold()).textSelection(.enabled)
                Text(Calendar.current.isDateInToday(alert.at) ? "Alert from \(alert.at.clock)" : "Alert from \(alert.at.formatted(.dateTime.weekday(.wide).day().month(.wide))), \(alert.at.clock)").font(.title3).foregroundStyle(.quiet)
                if live.now(tick.date) > alert.expires { Text("This alert is old.").font(.headline) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// An alert with no call yet: a phone ringing, or a test.
struct AlertScreen: View {
    let alert: PushAlert
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    AlertCard(alert: alert)
                    if let page = alert.incomingPage { IncomingDetails(page: page) }
                }
                .padding()
            }
                .safeAreaInset(edge: .top, spacing: 0) { Banners() }
                .navigationTitle("Alert").navigationBarTitleDisplayMode(.inline)
                .callDestination()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.medium, .large])
    }
}
