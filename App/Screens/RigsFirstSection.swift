import SizeUpKit
import SwiftUI

/// Settings: the rigs the person drives, each with a star. Starred ones are shown first when a call asks which rig.
struct RigsFirstSection: View {
    @Environment(RigStars.self) private var stars
    @Environment(OwnProfile.self) private var own
    @Environment(LiveHub.self) private var live

    var body: some View {
        let primary = own.profile?.member.unit ?? ""
        let codes = stars.listed(primary: primary, board: live.units)
        // (not somebody a call has asked nothing)
        if stars.isAsked != false, !codes.isEmpty {
            SwiftUI.Section {
                ForEach(codes, id: \.self) { row($0, primary: primary) }
                if stars.isAsked == nil { Text("Your other rigs are listed after a call").font(.subheadline).foregroundStyle(.quiet) }
                if stars.stars != nil {
                    Button { stars.reset() } label: { Text("Reset").font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect) }
                }
            } header: { ListHeading(title: "Rigs shown first") }
        }
    }

    private func row(_ code: String, primary: String) -> some View {
        let isOn = stars.stars?.contains(code) ?? (code == primary)
        return Button { stars.star(code, !isOn, primary: primary) } label: {
            HStack {
                Text(code).font(.title3.bold())
                if code == primary { Text("Your rig").font(.subheadline).foregroundStyle(.quiet) }
                Spacer()
                Image(systemName: isOn ? "star.fill" : "star").font(.title2).foregroundStyle(isOn ? Color.primary : .quiet).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(code == primary ? "\(code), your rig" : code)
        .accessibilityValue(isOn ? "Starred" : "Not starred")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
