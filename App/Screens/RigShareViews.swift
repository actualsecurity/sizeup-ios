import SizeUpKit
import SwiftUI

/// Over every screen while the person has to know: what this phone is saying of them or of their rig, or should be and
/// can't. It never says a rig is being shared before this phone counts for it.
struct RigBanner: View {
    @Environment(RigSharer.self) private var sharer
    @Environment(\.openURL) private var openURL

    var body: some View {
        banner
        if let refusal = sharer.session.notShown {
            Label([refusal.title, refusal.why?.words].compactMap { $0 }.joined(separator: " "), systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(BannerLook())
        }
    }

    @ViewBuilder private var banner: some View {
        let unsure = sharer.share.isUnsure && sharer.share.rig?.isShared == true && sharer.share.rig?.isThisPhone == true
        if sharer.share.removing != nil, sharer.share.removing != .sharing || sharer.share.rig != nil {
            // (until Sizeup has it: the person is told it hasn't yet)
            VStack(alignment: .leading, spacing: 2) {
                Label("Your location is not being shared", systemImage: "location.slash.fill").font(.headline)
                Text("No connection yet. Sizeup will be told when there is one.").font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(BannerLook())
        } else if let rig = sharer.share.rig, sharer.share.isAsking {
            // (in the banner's place: one question at a time)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Are you in \(rig.unit) now?", systemImage: "questionmark.circle.fill").font(.headline)
                    Text("Yes puts \(rig.unit) where this phone is, on everyone's map.").font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    unsent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    if let question = sharer.share.question(at: .now) {
                        wide("Yes") { await sharer.sayYes(question) }
                        wide("No") { sharer.sayNo(question) }
                    }
                    // (where it was before the question, it is still here: beside, so the banner is no taller)
                    if sharer.share.offersOut {
                        Button { Task { await sharer.say(inRig: false) } } label: {
                            Text("Not in the rig").font(.subheadline).underline().multilineTextAlignment(.center).frame(width: 84)
                                .frame(minHeight: 52).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .modifier(BannerLook())
            .disabled(sharer.session.isBusy)
        } else if let rig = sharer.share.rig, sharer.share.isSending || sharer.share.isLost || unsure {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(title(rig), systemImage: sharer.share.isReading && isPlaceUsed(rig) ? "location.fill" : "location.slash.fill")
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
                    } else if sharer.share.offer == .open {
                        Button("I'm in \(rig.unit)") { sharer.session.askMyself() }.underline().frame(minHeight: 44)
                            .disabled(sharer.session.isBusy)
                        unsent
                    } else if sharer.share.offer == .tooFar {
                        Text("Too far from the district to put \(rig.unit) on the map").font(.subheadline)
                    } else if let detail = detail(rig) {
                        Text(detail).font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // (on the way there is nothing to say yet: "Not coming", or Settings, ends it)
                if sharer.share.offersOut {
                    HStack(spacing: 8) {
                        if sharer.share.offersIn, !unsure { button("I'm in the rig", inRig: true) }     // (asked above when unsure)
                        button("Not in the rig", inRig: false)
                    }
                }
            }
            .modifier(BannerLook())
        }
    }

    private func title(_ rig: MyRig) -> LocalizedStringKey {
        if !sharer.share.isReading { return rig.isChoice ? "Your location is not being shared" : "\(rig.unit) is not being shared" }
        guard rig.isChoice else { return sharer.share.isCounted ? "Sharing \(rig.unit)'s location" : "\(rig.unit) isn't shown yet" }
        if rig.asks { return "Are you in \(rig.unit)?" }
        return switch rig.phase {
        case .onWay: "You're shown on your way"
        case .atFirehouse: "You're at the firehouse"
        case .left: "\(rig.unit) isn't shown yet"
        case .inRig: rig.reason == "standby" ? "Another phone is showing \(rig.unit)" : "You're in \(rig.unit)"
        case nil: "Getting \(rig.unit)"
        }
    }

    private func detail(_ rig: MyRig) -> LocalizedStringKey? {
        guard rig.isChoice else { return sharer.share.isCounted ? "Stay with the rig" : "It is once you leave the firehouse with it." }
        return switch rig.phase {
        case .onWay: rig.place.map { "To \($0)" }
        case .atFirehouse, .left: "Your location isn't on the map."
        case .inRig: rig.asks ? nil : rig.reason == "standby" ? "Yours stands by." : "This phone gives its location during the call"
        case nil: nil
        }
    }

    private func isPlaceUsed(_ rig: MyRig) -> Bool {
        rig.isChoice ? rig.phase == .onWay || rig.phase == .inRig && !rig.asks : sharer.share.isCounted
    }

    /// Their yes didn't get there: it isn't kept, so it is theirs to tap again.
    @ViewBuilder private var unsent: some View {
        if let failure = sharer.session.unsentYes {
            Label(failure == .unreachable ? "No connection. Your yes wasn't sent." : "Your yes wasn't sent.", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.bold())
        }
    }

    private func button(_ title: LocalizedStringKey, inRig: Bool) -> some View {
        wide(title) { await sharer.say(inRig: inRig) }
    }

    private func wide(_ title: LocalizedStringKey, _ tap: @escaping () async -> Void) -> some View {
        Button { Task { await tap() } } label: {
            Text(title).font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                .background(.white, in: .rect(cornerRadius: 10)).foregroundStyle(Color.drill)
        }
        .buttonStyle(.plain)
    }

    private struct BannerLook: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(.horizontal).padding(.vertical, 8).foregroundStyle(.white)
                .background(Color.drill, ignoresSafeAreaEdges: [])
        }
    }
}

extension RigRefusal {
    var title: String { String(localized: "\(unit) isn't shown.") }
}

extension RigRefusal.Why {
    var words: String {
        switch self {
        case .tooFar: String(localized: "Too far from the district.")
        case .otherPhone: String(localized: "Another phone is giving its location.")
        case .inQuarters: String(localized: "It's back in quarters.")
        case .notOnCall: String(localized: "It isn't on a call.")
        case .off: String(localized: "Rig location is off.")
        case .gettingOther: String(localized: "You're getting another rig.")
        }
    }
}

/// Asked once, after the first rig picked in an answer: whether this phone may share where it is while responding.
struct RigQuestion: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Share your location while responding?").font(.headline)
            Text("On the way to the firehouse, then as the rig. Only the latest place is kept. Everyone signed in sees it on the map.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)          // (all of it is read before saying yes)
            HStack(spacing: 8) {
                Button { Task { await sharer.agree(true) } } label: { Text("Share").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                Button { Task { await sharer.agree(false) } } label: { Text("Don't share").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered)
            }
            .font(.headline)
            if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .disabled(sharer.session.isBusy)
    }
}

/// In Settings, for a person set to a rig: which phone stands in for it, and the way to take that back.
struct RigSettingsSection: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        if let consent = sharer.share.consent {
            SwiftUI.Section("Rig") {
                Toggle("Share my location while responding", isOn: Binding(
                    get: { sharer.share.removing != .sharing && consent == .on },
                    set: { on in Task { await sharer.agree(on) } }))
                    .frame(minHeight: 44)
                if sharer.share.removing == .sharing { Text("Waiting for a connection to tell Sizeup.") }
                if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
            }
            .disabled(sharer.session.isBusy)
        } else if let rig = sharer.share.rig, !rig.isChoice {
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
        if let rig = sharer.share.rig, sharer.share.removing == nil, !sharer.share.isSending, !sharer.share.isLost, !(sharer.share.isUnsure && rig.isShared && rig.isThisPhone == true),
           !rig.isChoice || rig.reason == "not_in_rig" || sharer.share.isHeld {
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
