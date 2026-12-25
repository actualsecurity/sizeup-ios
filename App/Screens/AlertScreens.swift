import SizeUpKit
import SwiftUI

/// Whether alerts will wake this phone, and how to make them.
struct AlertSettingsScreen: View {
    @Environment(Alerts.self) private var alerts
    @Environment(AlertLine.self) private var line
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var isTestSent = false
    @Environment(Account.self) private var account
    @State private var isSigningOut = false

    var body: some View {
        NavigationStack {
            List {
                if let permission = alerts.permission {
                    SwiftUI.Section {
                        if !permission.isOn {
                            Fact(isGood: false, text: "Alerts are off on this phone")
                        } else {
                            Fact(isGood: permission.hasSound, text: permission.hasSound ? "Alerts are on" : "Alerts make no sound")
                            if !permission.isShown { Fact(isGood: false, text: "They don't all show on the screen") }
                            if permission.isSummarized { Fact(isGood: false, text: "The Scheduled Summary holds some back") }
                            if !permission.isCritical { Fact(isGood: permission.isTimeSensitive, text: permission.isTimeSensitive ? "Allowed through a Focus" : "A Focus holds them back") }
                            // (both the phone and the hub have to be ready for it)
                            let isCritical = permission.isCritical && line.standing?.sendsCritical ?? true
                            Fact(isGood: isCritical, text: isCritical ? "They sound on a muted phone" : "A muted phone stays silent")
                        }
                        if line.isBroken {
                            Fact(isGood: false, text: "The hub can't send alerts to this phone")
                            if let failure = line.failure { Text(failure.advice) }
                        } else if line.failure == nil, line.standing?.isRegistered == true {
                            Fact(isGood: true, text: "The hub knows this phone")
                        } else if let failure = line.failure, !line.isNotServed {
                            Fact(isGood: false, text: "The hub may not know this phone yet")
                            Text("\(failure.title). \(failure.advice)")
                        }
                        if permission.isUnasked {
                            Button(permission.isOn ? "Turn on critical alerts" : "Turn on alerts") { Task { await alerts.ask() } }.bold()
                        } else if !permission.isGood {
                            Button("Open Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }.bold()
                        }
                    } footer: {
                        if !Alerts.mayBeCritical { Text("A Focus can have its own setting for time-sensitive alerts. Sounding on a muted phone needs Apple's approval, which this version doesn't have.").foregroundStyle(.quiet) }
                    }
                    if let standing = line.standing { AlertChoicesSection(standing: standing) }
                    if permission.isOn, line.standing?.isRegistered == true, line.mayTest { HubTestSection(isCritical: permission.isCritical) }
                    if permission.isOn {
                        SwiftUI.Section {
                            Button(isTestSent ? "Sent. Lock the phone." : "Test alert in 5 seconds") {
                                isTestSent = true
                                Task {
                                    await alerts.test()
                                    try? await Task.sleep(for: .seconds(8))
                                    isTestSent = false
                                }
                            }
                            .disabled(isTestSent)
                        } footer: {
                            Text(line.standing == nil ? "This tests the phone, not the hub. The hub doesn't send alerts to the app yet: keep ntfy on."
                                 : "This tests the phone, not the hub. Keep ntfy on until an admin says otherwise.").foregroundStyle(.quiet)
                        }
                    }
                }
                if account.canSignOut {
                    SwiftUI.Section { Button("Sign out") { isSigningOut = true } }
                }
            }
            .confirmationDialog("Sign out of Sizeup?", isPresented: $isSigningOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            } message: { Text("This phone gets no calls or alerts until you sign in again.") }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .task { await line.readRole() }
            .navigationTitle("Alerts").navigationBarTitleDisplayMode(.inline)
            .callDestination()
            .toolbar { Button("Done") { dismiss() }.tint(.primary) }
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
            ScrollView { AlertCard(alert: alert).padding() }
                .safeAreaInset(edge: .top, spacing: 0) { Banners() }
                .navigationTitle("Alert").navigationBarTitleDisplayMode(.inline)
                .callDestination()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.medium, .large])
    }
}
