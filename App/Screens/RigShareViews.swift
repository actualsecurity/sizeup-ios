import SizeUpKit
import SwiftUI

/// Over every screen while the person has to know: this phone is saying where their rig is, or should be and can't.
struct RigBanner: View {
    @Environment(RigSharer.self) private var sharer
    @Environment(\.openURL) private var openURL

    var body: some View {
        let unsure = sharer.share.isUnsure && sharer.share.rig?.isShared == true && sharer.share.rig?.isThisPhone == true
        if let rig = sharer.share.rig, sharer.share.removing != nil {
            // (until Sizeup has it: the person is told it hasn't yet)
            VStack(alignment: .leading, spacing: 2) {
                Label("\(rig.unit) is not being shared", systemImage: "location.slash.fill").font(.headline)
                Text("No connection yet. The phone is still set for \(rig.unit) until it gets through.").font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(Color.drill, ignoresSafeAreaEdges: [])
        } else if let rig = sharer.share.rig, sharer.share.isSending || sharer.share.isLost || unsure {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(sharer.share.isReading ? "Sharing \(rig.unit)'s location" : "\(rig.unit) is not being shared",
                          systemImage: sharer.share.isReading ? "location.fill" : "location.slash.fill")
                        .font(.headline)
                    if unsure {
                        Button("I'm in the rig") { Task { await sharer.say(inRig: true) } }.underline().frame(minHeight: 44)
                    } else if sharer.share.isLost {
                        Text("No connection. Sharing stopped.").font(.subheadline)
                    } else if sharer.share.location == .unasked {
                        Button("Allow location") { sharer.ask() }.underline().frame(minHeight: 44)
                    } else if sharer.share.location != .granted {
                        Button(sharer.share.location == .off ? "Allow location in Settings" : "Turn on Precise Location") {
                            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                        }
                        .underline().frame(minHeight: 44)
                    } else {
                        Text("Stay with the rig").font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { Task { await sharer.say(inRig: false) } } label: {
                    Text("Not in the rig").font(.headline).padding(.horizontal, 12).frame(minHeight: 52)
                        .background(.white, in: .rect(cornerRadius: 10)).foregroundStyle(Color.drill)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal).padding(.vertical, 8)
            .foregroundStyle(.white)
            .background(Color.drill, ignoresSafeAreaEdges: [])
        }
    }
}

/// In Settings, for a person set to a rig: which phone stands in for it, and the way to take that back.
struct RigSettingsSection: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        if let rig = sharer.share.rig {
            SwiftUI.Section("Rig") {
                Text(rig.unit).font(.headline)
                if sharer.share.removing != nil {
                    Text("Waiting for a connection to take the phone off.")
                } else {
                    switch rig.isThisPhone {
                    case true?: Label("Its location comes from this phone", systemImage: "location")
                    case false?: Text("Its location comes from your other phone")
                    case nil: Text("No phone gives its location")
                    }
                }
                if rig.isThisPhone != true || sharer.share.removing != nil {
                    Button("Use this phone") { Task { await sharer.say(inRig: true) } }.bold().frame(minHeight: 44)
                }
                if rig.isThisPhone != nil, sharer.share.removing == nil {
                    Button(rig.isThisPhone == true ? "Stop using this phone" : "Stop using the other phone", role: .destructive) {
                        Task { await sharer.remove() }
                    }
                    .frame(minHeight: 44)
                }
                if sharer.session.cantRemove {
                    Label("This can't be done yet. Ask a Sizeup admin to clear the phone.", systemImage: "exclamationmark.triangle.fill")
                } else if let failure = sharer.session.failure {
                    Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical)
                }
            }
            .disabled(sharer.session.isBusy)
        }
    }
}

/// On the list of calls, for a person set to a rig: the one tap that sets this phone for it.
struct RigRow: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        if let rig = sharer.share.rig, sharer.share.removing == nil, !sharer.share.isSending, !sharer.share.isLost, !(sharer.share.isUnsure && rig.isShared && rig.isThisPhone == true) {
            VStack(alignment: .leading, spacing: 8) {
                if rig.isThisPhone == true, rig.reason == "not_in_rig" || sharer.share.isHeld {
                    Text("You're not in \(rig.unit)").font(.headline)
                    button("I'm in the rig")
                } else if rig.isThisPhone == true {
                    Label("This phone is \(rig.unit)'s", systemImage: "location").font(.headline)
                    Text("Open the app on a call to share its location.").foregroundStyle(.quiet)
                } else {
                    Text(rig.isThisPhone == false ? "Another phone shares \(rig.unit)'s location" : "No phone shares \(rig.unit)'s location yet").font(.headline)
                    Text("Only while \(rig.unit) is on a call or returning, this phone sends where it is. Only the latest place is kept. Everyone signed in sees it on the map.")
                    button(rig.isThisPhone == false ? "Use this phone instead" : "Use this phone")
                }
                if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
            }
            .padding(.vertical, 8)
        }
    }

    private func button(_ title: LocalizedStringKey) -> some View {
        Button { Task { await sharer.say(inRig: true) } } label: { Text(title).frame(maxWidth: .infinity, minHeight: 44) }
            .buttonStyle(.borderedProminent).font(.headline).disabled(sharer.session.isBusy)
    }
}
