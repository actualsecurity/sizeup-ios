import SizeUpKit
import SwiftUI

/// The person's own company, to pick, and the titles an admin gave them.
struct CompanySection: View {
    @Environment(OwnProfile.self) private var own

    var body: some View {
        Group {
            if let profile = own.profile, !profile.companies.isEmpty || !profile.member.titles.isEmpty {
                SwiftUI.Section {
                    if !profile.companies.isEmpty {
                        HStack {
                            Picker("Company", selection: choice(profile)) {
                                Text("None").tag(String?.none)
                                ForEach(profile.companies) { Text($0.name).tag(Optional($0.id)) }
                            }
                            if own.isSaving { ProgressView() }
                        }
                        .frame(minHeight: 44)
                        .disabled(own.isSaving)
                    }
                    if let home = profile.companies.first(where: { $0.id == profile.company })?.home { Label(home, systemImage: "house.fill") }
                    if !profile.member.titles.isEmpty { Text(profile.member.titles.map(\.name).joined(separator: " · ")).font(.headline) }
                    if let failure = own.failure {
                        Label("Not saved: \(words(failure))", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical)
                    }
                } header: { ListHeading(title: "You") }
            }
        }
    }

    private func words(_ failure: CompanyFailure) -> String {
        switch failure {
        case .tooOften(let wait): "Too many changes. \(CompanyFailure.tryAgain(after: wait))"
        case .hub(let why): why.title
        }
    }

    private func choice(_ now: Profile) -> Binding<String?> {
        .init { now.company } set: { company in
            guard company != now.company else { return }
            // (not the screen's own work: it goes on, and its failure is kept, if the screen closes)
            Task { await own.pick(company) }
        }
    }
}
