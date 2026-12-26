import AuthenticationServices
import SizeUpKit
import SwiftUI

struct SignInScreen: View {
    @Environment(Account.self) private var account
    @Environment(Alerts.self) private var alerts
    @Environment(Crew.self) private var crew
    @Environment(SiteAdditions.self) private var additions
    @Environment(\.webAuthenticationSession) private var browser

    var body: some View {
        VStack(spacing: 24) {
            // (signed out or not, the alert they came for)
            if let alert = alerts.tapped { AlertCard(alert: alert) }
            if crew.leftUnsent { Warning(text: "Your last answer or duty change wasn't sent. Tell them another way.") }
            if additions.left > 0, account.failure == .accountInactive {
                Warning(text: additions.left == 1 ? "1 site addition wasn't sent. It is still on this phone."
                        : "\(additions.left) site additions weren't sent. They are still on this phone.")
            } else if additions.left > 0 {
                Warning(text: additions.left == 1 ? "1 site addition wasn't sent. It is kept on this phone until the person who added it signs in."
                        : "\(additions.left) site additions weren't sent. They are kept on this phone until the person who added them signs in.")
            }
            Spacer()
            Image(systemName: "flame.fill").font(.system(size: 64)).foregroundStyle(Color.emergency).accessibilityHidden(true)
            Text("Sizeup").font(.largeTitle.bold())
            if let failure = account.failure {
                VStack(spacing: 4) {
                    Text(failure == .signInNeeded ? "This phone was signed out" : failure.title).font(.headline)
                    Text(failure.advice)
                }
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)
            }
            Spacer()
            Button { Task { await account.signIn(through: browser) } } label: {
                Text("Sign in").font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(account.isBusy)
        }
        .padding(24)
        .task(id: alerts.tapped) {
            guard let alert = alerts.tapped else { return }
            try? await Task.sleep(for: .seconds(max(0, alert.expires.timeIntervalSinceNow)))
            if !Task.isCancelled { alerts.tapped = nil }
        }
    }
}
