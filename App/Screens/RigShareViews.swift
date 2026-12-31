import SizeUpKit
import SwiftUI

/// Over every screen while the person has to know: what this phone is saying of them or of their rig, or should be and
/// can't. It never says a rig is being shared before this phone counts for it.
struct RigBanner: View {
    @Environment(RigSharer.self) private var sharer
    @Environment(Route.self) private var route
    @Environment(\.openURL) private var openURL

    var body: some View {
        let unsure = sharer.share.isUnsure && sharer.share.rig?.isShared == true && sharer.share.rig?.isThisPhone == true
        if sharer.share.stopsRig, sharer.share.removing != .sharing || sharer.share.rig != nil {
            // (until Sizeup has it: the person is told it hasn't yet)
            VStack(alignment: .leading, spacing: 2) {
                Label("Your location is not being shared", systemImage: "location.slash.fill").font(.headline)
                Text("No connection yet. Sizeup will be told when there is one.").font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(BannerLook())
        } else if let not = sharer.share.notMoved {
            // ("Responding with the rig" moved no rig; the answer stands)
            Label(not.why == "too_far" ? "Too far from the district to put \(not.unit) on the map" : "No location in time. \(not.unit) isn't on the map",
                  systemImage: "location.slash.fill")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(BannerLook())
        } else if let rig = sharer.share.rig, sharer.share.isSending || sharer.share.isLost || unsure || rig.isLeftBehind {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(title(rig), systemImage: sharer.share.isReading && isPlaceUsed(rig) ? "location.fill" : "location.slash.fill")
                        .font(.headline)
                    if unsure {
                        Button("I'm in the rig") { Task { await sharer.say(inRig: true) } }.underline().frame(minHeight: 44)
                    } else if rig.isLeftBehind, !sharer.share.isSending {
                        // (nothing is read, so there is nothing to allow)
                        Text("Your location isn't on the map.").font(.subheadline)
                    } else if sharer.share.isLost {
                        Text("No connection. Sharing stopped.").font(.subheadline)
                    } else if sharer.share.location == .unasked {
                        // (the app can still ask: its own Settings has the button, and may be open already)
                        if route.sheet == .settings {
                            Text("Location isn't allowed yet").font(.subheadline)
                        } else {
                            Button("Location isn't allowed yet. Open Settings") { route.out { route.sheet = .settings } }
                                .underline().frame(minHeight: 44)
                        }
                    } else if sharer.share.location != .granted {
                        Button(sharer.share.location == .off ? "Location is off. Open iOS Settings" : "Precise Location is off. Open iOS Settings") {
                            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                        }
                        .underline().frame(minHeight: 44)
                    } else if let detail = detail(rig) {
                        Text(detail).font(.subheadline)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // (on the way there is nothing to say yet: "Not coming", or Settings, ends it)
                if rig.isLeftBehind {
                    button("I'm in the rig", inRig: true)
                } else if !(rig.isChoice && rig.phase == .onWay || sharer.share.shownInOwnCar == .onWay) {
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
        if rig.isLeftBehind { return "\(rig.unit) left without you" }
        if !sharer.share.isReading { return rig.isChoice || sharer.share.shownInOwnCar != nil ? "Your location is not being shared" : "\(rig.unit) is not being shared" }
        // (a tied person in their own car: said as for anybody on the way)
        if let own = sharer.share.shownInOwnCar { return own == .atFirehouse ? "You're at the firehouse" : "You're shown on your way" }
        if sharer.session.signs { return title(bySigns: rig) }
        // (a hub that takes people along asks only when phone and rig are apart, and a tie only such a hub asks)
        if rig.asks { return !rig.isChoice || sharer.session.follows ? "Still in \(rig.unit)?" : "Are you in \(rig.unit)?" }
        guard rig.isChoice else { return sharer.share.isCounted ? "Sharing \(rig.unit)'s location" : "\(rig.unit) isn't shown yet" }
        return switch rig.phase {
        case .onWay: "You're shown on your way"
        case .atFirehouse: "You're at the firehouse"
        case .left: "\(rig.unit) isn't shown yet"
        case .inRig: rig.reason == "standby" ? "Another phone is showing \(rig.unit)" : "You're in \(rig.unit)"
        case nil: "Getting \(rig.unit)"
        }
    }

    /// Of a hub that tells whose phone is the rig by the signs (#1482). A tied phone's place is on no map until it is the
    /// rig, so on the way too it is said not to be shown.
    private func title(bySigns rig: MyRig) -> LocalizedStringKey {
        if let ask = sharer.share.question { return ask.isStill ? "Still in \(rig.unit)?" : "Are you in \(rig.unit)?" }
        if sharer.share.isRig { return "You're in \(rig.unit)" }
        return switch rig.phase {
        case .onWay where rig.isChoice: "You're shown on your way"
        case .atFirehouse: "You're at the firehouse"
        case .inRig where rig.reason == "standby": "Another phone is showing \(rig.unit)"
        case nil where rig.isChoice: "Getting \(rig.unit)"
        default: "\(rig.unit) isn't shown yet"
        }
    }

    private func detail(bySigns rig: MyRig) -> LocalizedStringKey? {
        if sharer.share.isRig { return "This phone gives its location during the call" }
        if sharer.share.isYesWaiting { return "Shown once \(rig.unit) is responding" }
        return switch rig.phase {
        case .onWay where rig.isChoice: rig.place.map { "To \($0)" }
        case .inRig where rig.reason == "standby": "Yours stands by."
        case nil where rig.isChoice: nil
        default: "Your location isn't on the map."
        }
    }

    private func detail(_ rig: MyRig) -> LocalizedStringKey? {
        if rig.isLeftBehind { return "You're shown in your own car" }
        if let own = sharer.share.shownInOwnCar {
            guard own == .onWay else { return "Your location isn't on the map." }
            return rig.place.map { "To \($0)" }
        }
        if sharer.session.signs { return detail(bySigns: rig) }
        guard rig.isChoice else {
            if rig.asks { return "Your location isn't on the map." }
            return sharer.share.isCounted ? "Stay with the rig" : "It is once you leave the firehouse with it."
        }
        return switch rig.phase {
        case .onWay: rig.place.map { "To \($0)" }
        case .atFirehouse, .left: "Your location isn't on the map."
        case .inRig: rig.asks ? nil : rig.reason == "standby" ? "Yours stands by." : "This phone gives its location during the call"
        case nil: nil
        }
    }

    private func isPlaceUsed(_ rig: MyRig) -> Bool {
        if rig.isLeftBehind { return true }
        if sharer.share.shownInOwnCar == .onWay { return true }
        if sharer.session.signs { return sharer.share.isRig || rig.isChoice && (rig.phase == .onWay || rig.phase == .inRig && rig.reason == "standby") }
        return rig.isChoice ? rig.phase == .onWay || rig.phase == .inRig && !rig.asks : !rig.asks && sharer.share.isCounted
    }

    private func button(_ title: LocalizedStringKey, inRig: Bool) -> some View {
        Button { Task { await sharer.say(inRig: inRig) } } label: {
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

/// Asked once, on the list of calls: whether this phone may share where it is while responding.
struct RigQuestion: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Share your location while responding?").font(.headline)
            Text(words)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)          // (all of it is read before saying yes)
            HStack(spacing: 8) {
                Button { Task { await sharer.agree(true) } } label: { Text("Share").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                Button { Task { await sharer.agree(false) } } label: { Text("Don't share").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).tint(.primary)
            }
            .font(.headline)
            if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .disabled(sharer.session.isBusy)
    }

    private var words: LocalizedStringKey { SharingWords.of(sharer.share) }
}

/// Asked once of whoever said yes to the old words: what is new, and that the rest stays.
struct RigChangedQuestion: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Location sharing has changed").font(.headline)
            Text(SharingWords.new(sharer.share))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)          // (all of it is read before saying yes)
            VStack(spacing: 8) {
                Button { Task { await sharer.agree(true) } } label: { Text("Share this too").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                Button { sharer.keepOld() } label: { Text("Keep it as it was").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).tint(.primary)
            }
            .font(.headline)
            if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .disabled(sharer.session.isBusy)
    }
}

/// Under the switch of a yes to the old words: the yes to the rest, whenever they like.
private struct RigRestRow: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        if sharer.share.isYesToOldWords {
            VStack(alignment: .leading, spacing: 4) {
                Text("New: your car if the rig leaves without you, and the route and your name kept.").font(.subheadline)
                Button("Share this too") { Task { await sharer.agree(true) } }.bold().frame(minHeight: 44)
                    .buttonStyle(.borderless)
            }
        }
    }
}

/// What a yes to sharing says, in the card and under the switch.
private enum SharingWords {
    /// What the new words add to the old ones.
    static func new(_ share: RigShare) -> LocalizedStringKey {
        if let rig = share.rig, rig.isSharingOwnCar {
            return """
                New: if \(rig.unit) leaves without you, your own car is shown until you reach the scene or a firehouse, or stop somewhere for a few minutes.

                \(rig.unit)'s route is kept for a year under the rig's name, not yours. Your name may be listed with the call as on the rig. Officers and admins see both.

                The rest stays as it is.
                """
        }
        return """
            New: if the rig leaves without you, your own car is shown until you reach the scene or a firehouse, or stop somewhere for a few minutes.

            The rig's route is kept for a year under the rig's name, not yours. Your name may be listed with the call as on the rig. Officers and admins see both.

            The rest stays as it is.
            """
    }

    static func of(_ share: RigShare) -> LocalizedStringKey {
        let own = share.rig.flatMap { $0.isSharingOwnCar ? $0.unit : nil }
        // (under a switch that is on: what they said yes to, not what they haven't)
        guard share.knowsNewWords, !share.isYesToOldWords else {
            if let own { return "Shows you in your own car, on your way to the firehouse. Everyone signed in sees it on the map. \(own)'s location works either way." }
            return "On the way to the firehouse, then as the rig. Only the latest place is kept. Everyone signed in sees it on the map."
        }
        // (the three things: shown after the rig has left, the route kept, and the list of who was on it)
        if let own {
            return """
                Shows you in your own car on your way to the firehouse, and if \(own) leaves without you, until you reach the scene or a firehouse, or stop somewhere for a few minutes. Everyone signed in sees it on the map.

                \(own)'s route is kept for a year under the rig's name, not yours. Your name may be listed with the call as on the rig. Officers and admins see both.

                \(own)'s location works either way.
                """
        }
        return """
            On the way to the firehouse, then as the rig. If the rig leaves without you, your own car is shown until you reach the scene or a firehouse, or stop somewhere for a few minutes. Everyone signed in sees it on the map.

            The rig's route is kept for a year under the rig's name, not yours. Your name may be listed with the call as on the rig. Officers and admins see both.
            """
    }
}

/// Once, of a person who said yes on a phone iOS never asked.
struct RigAllowQuestion: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        RigCard(title: "Allow location?", words: "You share your location while responding. iOS asks next.",
                yes: "Continue") {
            sharer.allowNoMore()
            sharer.ask()
        } no: { sharer.allowNoMore() }
    }
}

/// Once, of a person who said yes and has only "While Using".
struct RigAlwaysQuestion: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        RigCard(title: "Allow location “Always”?", words: "You share your location while responding. iOS asks next.",
                yes: "Continue") { sharer.continueToAlways() } no: { sharer.offerNoMore() }
    }
}

/// A yes that the iPhone doesn't let through: said until closed.
struct RigRefusedCard: View {
    @Environment(RigSharer.self) private var sharer
    @Environment(\.openURL) private var openURL

    var body: some View {
        RigCard(title: "This iPhone doesn't allow location", words: nil, yes: "Open iOS Settings") {
            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
        } no: { sharer.closeOff() }
    }
}

private struct RigCard: View {
    let title: LocalizedStringKey
    let words: LocalizedStringKey?
    let yes: LocalizedStringKey
    let act: () -> Void
    let no: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let words { Text(words).font(.subheadline).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                Button(action: act) { Text(yes).frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.borderedProminent)
                Button(action: no) { Text(words == nil ? "Close" : "Not now").frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(.bordered).tint(.primary)
            }
            .font(.headline)
        }
        .padding(12)
        .background(.quaternary, in: .rect(cornerRadius: 12))
    }
}

/// In Settings: whether the person shares their location, or which phone stands in for their rig, and what iOS allows.
struct RigSettingsSection: View {
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        // (a tied person has their rig's part, with the switch for their own car in it)
        if let consent = sharer.share.consent, sharer.share.rig?.isSharingOwnCar != true {
            let isOn = sharer.share.removing != .sharing && consent == .on
            SwiftUI.Section {
                Toggle("Share my location while responding", isOn: Binding(
                    get: { isOn }, set: { on in Task { await sharer.agree(on) } }))
                    .frame(minHeight: 44)
                Text(SharingWords.of(sharer.share))
                    .font(.subheadline).foregroundStyle(.quiet)
                RigRestRow()
                if sharer.share.removing == .sharing { Text("Waiting for a connection to tell Sizeup.") }
                if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
                LocationAllowed(isShared: isOn)
            } header: { ListHeading(title: "Location") }
            .disabled(sharer.session.isBusy)
        } else if let rig = sharer.share.rig, !rig.isChoice {
            SwiftUI.Section {
                Text(rig.unit).font(.headline)
                if sharer.share.stopsRig {
                    Text("Waiting for a connection to take the phone off.")
                } else {
                    switch rig.isThisPhone {
                    case true?:
                        Label("This phone is \(rig.unit)'s", systemImage: "location")
                        Text("Open the app on a call to share its location.").foregroundStyle(.quiet)
                    case false?: Text("Another phone shares \(rig.unit)'s location")
                    case nil: Text("No phone shares \(rig.unit)'s location yet")
                    }
                }
                if let consent = sharer.share.consent, rig.isSharingOwnCar {
                    Toggle("Show me on my way", isOn: Binding(
                        get: { sharer.share.removing != .sharing && consent == .on }, set: { on in Task { await sharer.agree(on) } }))
                        .frame(minHeight: 44)
                    Text(sharer.share.knowsNewWords && !sharer.share.isYesToOldWords ? SharingWords.of(sharer.share) : "In your own car, to the firehouse. Everyone signed in sees it on the map. Off doesn't stop \(rig.unit)'s location.")
                        .font(.subheadline).foregroundStyle(.quiet)
                    RigRestRow()
                    if sharer.share.removing == .sharing { Text("Waiting for a connection to tell Sizeup.") }
                }
                if rig.isThisPhone != true || sharer.share.stopsRig {
                    // (a route is kept only of a yes to the new words)
                    Text(sharer.share.isYesToNewWords
                         ? "Only while \(rig.unit) is on a call or returning, this phone sends where it is. \(rig.unit)'s route is kept for a year. Everyone signed in sees it on the map."
                         : "Only while \(rig.unit) is on a call or returning, this phone sends where it is. Only the latest place is kept. Everyone signed in sees it on the map.")
                        .font(.subheadline).foregroundStyle(.quiet)
                    Button(rig.isThisPhone == false ? "Use this phone instead" : "Use this phone") { Task { await sharer.say(inRig: true) } }
                        .bold().frame(minHeight: 44)
                }
                // (not while a no is still owed: taking the phone off would take its place)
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
                LocationAllowed(isShared: rig.isThisPhone == true && !sharer.share.stopsRig)
            } header: { ListHeading(title: "Location") }
            .disabled(sharer.session.isBusy)
        }
    }
}

/// What iOS really allows, and the way to where only iOS can change it.
private struct LocationAllowed: View {
    let isShared: Bool
    @Environment(RigSharer.self) private var sharer
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch sharer.share.location {
        case .unasked:
            Text("iOS hasn't asked about location yet")
            if isShared { Button("Allow location") { sharer.askAlways() }.bold().frame(minHeight: 44) }
        case .off: wrong("This iPhone doesn't allow location")
        case .imprecise: wrong("Precise Location is off")
        case .granted: Text(sharer.isAlways ? "iOS allows location: Always" : "iOS allows location: While Using the App")
        }
        if isShared {
            // (true of "Always" too: nothing starts a share while the app is closed)
            Text("Sharing starts when you open the app on a call, and goes on with the screen locked. Answering from the lock screen starts none.")
                .font(.subheadline).foregroundStyle(.quiet)
        }
        if sharer.share.location != .unasked {
            if !isShared { Text("To take the permission back, use iOS Settings.").font(.subheadline).foregroundStyle(.quiet) }
            Button("Open iOS Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                .frame(minHeight: 44)
        }
    }

    private func wrong(_ text: LocalizedStringKey) -> some View {
        Label { Text(text).font(.headline) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
    }
}

/// On the list of calls, for a person tied to a rig: what is needed while it is out.
struct RigRow: View {
    let isBoardFresh: Bool
    @Environment(RigSharer.self) private var sharer

    var body: some View {
        if let rig = sharer.share.rig, sharer.share.mayAskOfTheRig(isBoardFresh: isBoardFresh), !sharer.share.stopsRig, !sharer.share.isSending, !sharer.share.isLost, !(sharer.share.isUnsure && rig.isShared && rig.isThisPhone == true) {
            if rig.isThisPhone == true, rig.reason == "not_in_rig" || sharer.share.isHeld {
                VStack(alignment: .leading, spacing: 8) {
                    Text("You're not in \(rig.unit)").font(.headline)
                    Button { Task { await sharer.say(inRig: true) } } label: { Text("I'm in the rig").frame(maxWidth: .infinity, minHeight: 44) }
                        .buttonStyle(.borderedProminent).font(.headline).disabled(sharer.session.isBusy)
                    failure
                }
                .padding(.vertical, 8)
            } else if !rig.isChoice, rig.isShared, rig.isThisPhone != true {
                // (on a call or returning, and no place of it comes from the person's own phone)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(rig.isThisPhone == false ? "Another phone shares \(rig.unit)'s location" : "No phone shares \(rig.unit)'s location").font(.subheadline)
                        Spacer()
                        Button("Use this phone") { Task { await sharer.say(inRig: true) } }
                            .buttonStyle(.borderedProminent).font(.subheadline.bold()).frame(minHeight: 44).disabled(sharer.session.isBusy)
                    }
                    failure
                }
            }
        }
    }

    @ViewBuilder private var failure: some View {
        if let failure = sharer.session.failure { Label(failure.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Color.critical) }
    }
}
