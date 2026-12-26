import SizeUpKit
import SwiftUI

/// The person's own company, to pick, and the titles an admin gave them.
struct CompanySection: View {
    @Binding var profile: Profile?
    @State private var isSaving = false
    @State private var failure: HubFailure?
    private let hub = Hub.configured.client

    var body: some View {
        Group {
            if let profile, !profile.companies.isEmpty || !profile.member.titles.isEmpty {
                SwiftUI.Section {
                    if !profile.companies.isEmpty {
                        HStack {
                            Picker("Company", selection: choice(profile)) {
                                Text("None").tag(String?.none)
                                ForEach(profile.companies) { Text($0.name).tag(Optional($0.id)) }
                            }
                            if isSaving { ProgressView() }
                        }
                        .frame(minHeight: 44)
                        .disabled(isSaving)
                    }
                    if let home = profile.companies.first(where: { $0.id == profile.company })?.home { Label(home, systemImage: "house.fill") }
                    if !profile.member.titles.isEmpty { Text(profile.member.titles.map(\.name).joined(separator: " · ")).font(.headline) }
                    if let failure { Label("Not saved: \(failure.title)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
                } header: { ListHeading(title: "You") }
            }
        }
    }

    private func choice(_ now: Profile) -> Binding<String?> {
        .init { now.company } set: { company in
            guard company != now.company, let hub else { return }
            Task {
                (isSaving, failure) = (true, nil)
                do throws(HubFailure) { profile = try await hub.setCompany(company) } catch {
                    failure = error
                    // (the list may have changed)
                    if let read = try? await hub.profile() { profile = read }
                }
                isSaving = false
            }
        }
    }
}
