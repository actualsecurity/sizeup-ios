import SizeUpKit
import SwiftUI

/// Whether alerts will wake this phone, and how to make them.
struct AlertSettingsScreen: View {
    @Environment(Alerts.self) private var alerts
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var isTestSent = false

    var body: some View {
        NavigationStack {
            List {
                if let permission = alerts.permission {
                    SwiftUI.Section {
                        Fact(isGood: permission.isOn && permission.hasSound, text: !permission.isOn ? "Alerts are off on this phone" : permission.hasSound ? "Alerts are on" : "Alerts make no sound")
                        if permission.isOn {
                            Fact(isGood: permission.isTimeSensitive, text: permission.isTimeSensitive ? "They come through a Focus" : "A Focus holds them back")
                            Fact(isGood: permission.isCritical, text: permission.isCritical ? "They sound on a muted phone" : "A muted phone stays silent")
                        }
                        if permission.isUnasked {
                            Button("Turn on alerts") { Task { await alerts.ask() } }.bold()
                        } else if !permission.isGood {
                            Button("Open Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }.bold()
                        }
                    } footer: {
                        if !Alerts.mayBeCritical { Text("Sounding on a muted phone needs Apple's approval, which this version doesn't have.").foregroundStyle(.quiet) }
                    }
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
                            Text("This tests the phone, not the hub. The hub doesn't send alerts to the app yet: keep ntfy on.").foregroundStyle(.quiet)
                        }
                    }
                }
            }
            .navigationTitle("Alerts").navigationBarTitleDisplayMode(.inline)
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
    var isGood: Bool { isOn && hasSound && isTimeSensitive && (isCritical || !Alerts.mayBeCritical) }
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
                Text("Alert from \(alert.at.clock)").font(.title3).foregroundStyle(.quiet)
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
                .navigationDestination(for: SizeUp.ID.self) { SizeUpScreen(id: $0) }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        .presentationDetents([.medium, .large])
    }
}
