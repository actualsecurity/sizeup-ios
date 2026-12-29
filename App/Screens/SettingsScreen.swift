import SizeUpKit
import SwiftUI

/// What the person has set, behind "…" on the list of calls. Alerts have their own screen, from the row here.
struct SettingsScreen: View {
    @Environment(Account.self) private var account
    @Environment(SiteAdditions.self) private var additions
    @Environment(OwnProfile.self) private var own
    @Environment(Route.self) private var route
    @Environment(AlertLine.self) private var line
    @Environment(Alerts.self) private var alerts
    @Environment(\.dismiss) private var dismiss
    @State private var isSigningOut = false
    @State private var isAutoShown = false

    private var unsent: Int { additions.unsent }

    var body: some View {
        NavigationStack {
            List {
                RigSettingsSection()
                SwiftUI.Section {
                    AutoDutyRow(isShown: $isAutoShown)
                    Button { route.sheet = .alertSettings } label: {
                        HStack {
                            Text("Alerts").font(.headline)
                            Spacer()
                            switch line.summary(phoneAllows: alerts.permission?.allows) {
                            case .on: EmptyView()
                            case .someOff: Text("Some off").foregroundStyle(.quiet)
                            case .off: Text("Off").font(.headline).foregroundStyle(Color.critical)
                            }
                            Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                        }
                        .frame(minHeight: 44).contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                    .buttonStyle(.plain)
                }
                CompanySection()
                RigsFirstSection()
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
            .sheet(isPresented: $isAutoShown) { AutoDutyScreen() }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .task { await own.read() }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .callDestination()
            .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }
}
