import SizeUpKit
import SwiftUI

/// The person's own answer for a call: one tap, and one tap to change it.
struct MyAnswer: View {
    let call: SizeUp.ID
    /// Answered, and asking for the buttons again.
    @Binding var isChanging: Bool
    @Environment(Crew.self) private var crew
    @Environment(LockScreen.self) private var lock
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route

    @Environment(RigSharer.self) private var sharer
    /// A driver or an officer going to the station says which rig too.
    private var isAskedForRig: Bool { crew.coming[call]?.rigChoice != nil }
    private var hasRigs: Bool { crew.coming[call]?.rigChoice.map { !$0.rigs.isEmpty || !$0.others.isEmpty } ?? false }
    /// The page has something on it, rigs or stations: with neither it doesn't open.
    private var hasPage: Bool { hasRigs || crew.coming[call]?.rigChoice?.firehouses.isEmpty == false }
    private var isUnsent: Bool { crew.unsent(.call(call)) != nil }

    /// Short of room: the four in one row.
    let isShort: Bool
    /// They have just moved, or a finger is on one: see `SizeUpScreen`.
    let isSettling: Bool
    /// A button is not turned off under a finger: lifting it is then heard, and refused.
    let isTouching: Bool
    let settle: () -> Void
    let touch: (Bool) -> Void
    @State private var isPickingRig = false
    @State private var isPickingOther = false
    /// The button whose tap did nothing: it says so.
    @State private var refused = Refusals()

    /// Deaf, for one no finger is on.
    private var isOff: Bool { isSettling && !isTouching }

    private func refusal(_ key: String, _ words: String = String(localized: "Not sent. Tap again")) -> Refusal {
        Refusal(key: key, words: words, isOff: isOff, refused: $refused) { touch(false) }
    }

    private func touched(_ key: String) -> Touched {
        Touched { isDown in
            refused.press(key, isDown: isDown)
            touch(isDown)
        }
    }

    /// Whether a tap may do what its button says; one that may not is answered on the button.
    private func takes(_ key: String) -> Bool {
        refused.takes(key, isSettling: isSettling)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let mine = crew.mine(call), !isChanging {
                answered(mine)
                myUnit
                if crew.isAutomatic(call) {
                    HStack {
                        Text("Sent by a shortcut").font(.subheadline).foregroundStyle(.quiet)
                        Spacer()
                        Button("Undo") { if takes("undo") { Task { await crew.undo(call) } } }
                            .font(.headline).foregroundStyle(.tint).padding(.horizontal, 16).frame(minHeight: 44).contentShape(.rect)
                            .buttonStyle(touched("undo"))
                            .disabled(isOff)
                            .modifier(refusal("undo"))
                    }
                }
            } else {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    if isShort {
                        GridRow { choice(.toStation); choice(.toScene); choice(.arrived); choice(.notComing) }
                        if offersRig { GridRow { withRig.gridCellColumns(4) } }
                    } else {
                        GridRow { choice(.toStation); choice(.toScene) }
                        if offersRig { GridRow { withRig.gridCellColumns(2) } }
                        GridRow { choice(.arrived); choice(.notComing) }
                    }
                }
                // (back to the one line, with nothing sent)
                if isChanging, let mine = crew.mine(call) {
                    Button { if takes("keep") { isChanging = false } } label: {
                        Text("Keep \(mine.title)").font(.headline).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(touched("keep"))
                    .disabled(isOff)
                    .modifier(refusal("keep", String(localized: "Tap again")))
                }
                // (the banner says what to do about it)
                if isUnsent { Text(sending).font(.headline).foregroundStyle(crew.isStuck ? Color.primary : .quiet) }
            }
            if isAskedForRig, hasPage || crew.getting(call)?.rig != nil, crew.mine(call) == .toStation { rigButton }
            // (for this call: they picked the rig here, or the board has it on it)
            if sharer.share.isShownOnTheWay, crew.getting(call)?.rig != nil || sharer.share.rig?.calls?.contains(call) == true { onTheWay }
        }
        .onDisappear { touch(false) }
        .onChange(of: isSettling) { _, isSettling in if isSettling { refused.buttonsMoved() } }
        // (made anew under a finger, a button never says it was lifted; and they have moved, whatever else has)
        .onChange(of: isShort) {
            touch(false)
            settle()
        }
        // (the buttons come back where the one line was: its answer was not taken, or "Change" was tapped)
        .onChange(of: crew.mine(call) == nil) { _, isGone in
            touch(false)
            if isGone { settle() }
        }
        .onChange(of: isChanging) { _, isChanging in if isChanging { settle() } }
    }

    /// Said quietly; the way to stop it is behind it.
    private var onTheWay: some View {
        Button { if takes("way") { route.sheet = .settings } } label: {
            HStack {
                Image(systemName: "location.fill").accessibilityHidden(true)
                Text("You're shown on your way")
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.subheadline).foregroundStyle(.quiet).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(touched("way"))
        .disabled(isOff)
        .modifier(refusal("way", String(localized: "Tap again")))
    }

    private var sceneRigs: [RigChoice.Rig] { crew.coming[call]?.rigChoice?.sceneRigs ?? [] }
    private var sceneOthers: [RigChoice.Rig] { crew.coming[call]?.rigChoice?.sceneOthers ?? [] }
    private var offersRig: Bool { !sceneRigs.isEmpty || !sceneOthers.isEmpty }

    /// The rig of "Responding with the rig", when that is their answer.
    private var myRigName: String? { crew.mine(call) == .toScene ? crew.gettingRig(call) : nil }

    private func others(_ rig: RigChoice.Rig) -> [Member] { crew.coming[call]?.getting(rig.id) ?? [] }

    /// One tap with one rig to name, else the short list.
    private var withRig: some View {
        let one = sceneRigs.count == 1 && sceneOthers.isEmpty ? sceneRigs.first : nil
        let isMine = myRigName != nil
        return Button {
            guard takes("rig") else { return }
            if let one { respond(with: one) } else { isPickingRig = true }
        } label: {
            Label {
                VStack(spacing: 0) {
                    Text(one.map { "Responding with \($0.name)" } ?? "Responding with the rig")
                    // (with one rig there is no list: who has it is said on the button)
                    if !isMine, let taken = one.flatMap({ RigPage.taken(by: others($0)) }) { Text(taken).font(.footnote.bold()) }
                }
            } icon: { Image(systemName: isMine ? "checkmark.circle.fill" : "truck.box.fill") }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(isMine && !isUnsent ? .white : .primary)
                .background(isMine && !isUnsent ? Color.good : Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                .contentShape(.rect)
        }
        .buttonStyle(touched("rig"))
        .accessibilityLabel(one.map { "Responding with \(RigPage.offered($0.name, others($0)))" } ?? "Responding with the rig")
        .accessibilityAddTraits(isMine ? .isSelected : [])
        .disabled(isOff)
        .modifier(refusal("rig"))
        .confirmationDialog("Which rig are you in?", isPresented: $isPickingRig, titleVisibility: .visible) {
            // (none of their own: the rest at once)
            rigButtons(sceneRigs.isEmpty ? sceneOthers : sceneRigs)
            if !sceneRigs.isEmpty, !sceneOthers.isEmpty {
                // (the first list has to be gone before the next can come)
                Button("Other rigs") { Task { isPickingOther = true } }
            }
        } message: {
            if crew.coming[call]?.rigChoice?.isSceneCrewOnly == true { Text("You'll ride as crew") }
        }
        .background {
            Color.clear.confirmationDialog("Other rigs", isPresented: $isPickingOther, titleVisibility: .visible) { rigButtons(sceneOthers) }
        }
    }

    private func rigButtons(_ rigs: [RigChoice.Rig]) -> some View {
        ForEach(rigs) { rig in Button(RigPage.offered(rig.name, others(rig))) { respond(with: rig) } }
    }

    private func respond(with rig: RigChoice.Rig) {
        crew.say(.answer(.toScene, call: call, getting: .init(place: nil, rig: rig.id)))
        lock.answered(.toScene, to: call, isNotice: live.listed(call)?.isNotice == true)
        isChanging = false
        Task { await sharer.respondedWith(rig.name, call: call) }
    }

    /// What became of the unit the person's answer puts on the call (#1422).
    @ViewBuilder private var myUnit: some View {
        // (on the call, with the rig they answered with: the line above has said it)
        if !isUnsent, let unit = crew.coming[call]?.myUnit, !(unit.state == "on" && unit.name == myRigName) {
            Text(unit.line()).font(.subheadline.bold()).accessibilityLabel(unit.line(spoken: true))
        }
    }

    private var sending: String { crew.isStuck ? String(localized: "Not sent yet") : String(localized: "Sending") }

    /// Once answered, one line.
    private func answered(_ answer: Statement.Answer) -> some View {
        let isSent = !isUnsent
        let sharing = crew.sharingRig(call)
        let title = myRigName.map { sharing.isEmpty ? String(localized: "Responding with \($0)") : String(localized: "Responding: \(RigPage.with($0, sharing))") } ?? answer.title
        let spoken = myRigName.map { String(localized: "Responding with \(RigPage.with($0, sharing, inFull: true))") } ?? answer.title
        return HStack(spacing: 8) {
            Label(isSent ? title : "\(title) · \(sending)", systemImage: isSent ? "checkmark.circle.fill" : "arrow.up.circle")
                .font(.headline)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .foregroundStyle(isSent ? .white : .primary)
                .background(isSent ? answer.color : Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(answer.color, lineWidth: 3) }
                .accessibilityLabel(isSent ? "Your answer: \(spoken)" : "Your answer: \(spoken). \(sending)")
            Button { if takes("change") { isChanging = true } } label: {
                Text("Change").font(.headline).padding(.horizontal, 16).frame(minHeight: 52)
                    .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
            }
            .buttonStyle(touched("change"))
            .accessibilityHint("Shows the answers again")
            .disabled(isOff)
            .modifier(refusal("change", String(localized: "Tap again")))
        }
    }

    private var rigButton: some View {
        let name = crew.gettingName(call), getting = crew.getting(call)
        // (a station with no rig, or nothing but stations to pick from)
        let isStation = getting?.rig == nil && (getting?.place != nil || !hasRigs)
        let none = isStation ? String(localized: "Choose a station") : String(localized: "Choose a rig")
        return Button { if takes("rigs") { route.sheet = .rigs(call) } } label: {
            HStack {
                Label(name ?? none, systemImage: isStation ? "house.fill" : "truck.box.fill").multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.headline)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(touched("rigs"))
        .accessibilityLabel(crew.gettingName(call, inFull: true).map { isStation ? "Your station: \($0)" : "Your rig: \($0)" } ?? none)
        .disabled(isOff)
        .modifier(refusal("rigs", String(localized: "Tap again")))
    }

    private func choice(_ answer: Statement.Answer) -> some View {
        let isMine = crew.mine(call) == answer && !(answer == .toScene && myRigName != nil)
        let key = "answer \(answer.title)"
        return Button {
            guard takes(key) else { return }
            let asksRig = answer == .toStation && isAskedForRig && (hasPage || crew.getting(call)?.rig != nil)
            // (said at once: closing the question, or a phone put away, never costs the answer. Said again, it would lose the rig)
            // (the same answer from a shortcut is made the person's own)
            if !(asksRig && isMine && !crew.isAutomatic(call)) {
                crew.say(.answer(answer, call: call))
                lock.answered(answer, to: call, isNotice: live.listed(call)?.isNotice == true)
            }
            if asksRig { route.sheet = .rigs(call) }
            isChanging = false
        } label: {
            // (filled only once the hub has it)
            Label(answer.title, systemImage: isMine ? (isUnsent ? "arrow.up.circle" : "checkmark.circle.fill") : answer.symbol)
                .labelStyle(AnswerLabel(isStacked: isShort))
                .font(isShort ? .footnote.bold() : .headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(isMine && !isUnsent ? .white : .primary)
                .background(isMine && !isUnsent ? answer.color : Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                .overlay { if isMine { RoundedRectangle(cornerRadius: 12).strokeBorder(answer.color, lineWidth: 3) } }
                .contentShape(.rect)
        }
        .buttonStyle(touched(key))
        .accessibilityAddTraits(isMine ? .isSelected : [])
        .disabled(isOff)
        .modifier(refusal(key))
    }
}

/// Beside its symbol, or under it where four share a row.
private struct AnswerLabel: LabelStyle {
    let isStacked: Bool

    func makeBody(configuration: Configuration) -> some View {
        let layout = isStacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 8))
        layout { configuration.icon; configuration.title.lineLimit(1).minimumScaleFactor(0.8) }
    }
}

/// Says when a finger is on the button.
struct Touched: ButtonStyle {
    let touch: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
            .onChange(of: configuration.isPressed) { _, isPressed in touch(isPressed) }
    }
}

/// A button that has just moved takes no tap (so that nobody presses the wrong one), and says so on itself: a tap is
/// never lost without a word (#129). Nothing is moved or resized by it.
struct Refusal: ViewModifier {
    let key: String
    let words: String
    /// Turned off: what is over it then hears the tap.
    let isOff: Bool
    @Binding var refused: Refusals
    /// Made anew under a finger, a button never says it was lifted.
    let gone: () -> Void
    /// A finger is on what hears the tap of a button that is off: that stays until the finger is lifted, also when the
    /// button is on again under it.
    @State private var isPressed = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isOff || isPressed {
                    Button { refused.say(key) } label: { Color.clear.contentShape(.rect) }
                        .buttonStyle(Touched { isPressed = $0 })
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if refused.key == key {
                    Text(words).font(.subheadline.bold()).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .foregroundStyle(.black)
                        .background(Color.stale, in: .rect(cornerRadius: 12))
                        .allowsHitTesting(false)
                        .task(id: refused.count) {
                            AccessibilityNotification.Announcement(words).post()
                            try? await Task.sleep(for: .seconds(4))
                            if !Task.isCancelled { refused.quiet() }
                        }
                }
            }
            .sensoryFeedback(.error, trigger: refused.key == key ? refused.count : 0) { _, new in new > 0 }
            .onDisappear(perform: gone)
    }
}

/// Says the person has seen a notice: one tap, never taken back, and never an answer. It is sent as answers are.
struct AcknowledgeButton: View {
    let call: SizeUp.ID
    @Environment(Crew.self) private var crew

    var body: some View {
        let isUnsent = crew.unsent(.notice(call)) != nil
        Button { crew.say(.acknowledge(call: call)) } label: {
            Label(!isUnsent ? "Acknowledge" : crew.isStuck ? "Not sent yet" : "Sending", systemImage: isUnsent ? "arrow.up.circle" : "checkmark")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(isUnsent ? Color.primary : .white)
                .background(isUnsent ? Color(uiColor: .secondarySystemBackground) : .good, in: .rect(cornerRadius: 12))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isUnsent)
    }
}

/// Who has seen a notice, and when. Nobody here is coming.
struct AcknowledgedSection: View {
    let call: SizeUp
    @Environment(Crew.self) private var crew

    var body: some View {
        if !call.acknowledged.isEmpty {
            Section(title: "Acknowledged") {
                ForEach(call.acknowledged) { one in
                    HStack(alignment: .firstTextBaseline) {
                        if one.person == crew.person { Text("You").font(.title3.bold()) } else { MemberName(member: one.member) }
                        Spacer()
                        Text(one.at.clock).font(.subheadline).monospacedDigit().foregroundStyle(.quiet)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct Warning: View {
    let text: LocalizedStringKey
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.headline).foregroundStyle(.black).padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.stale, in: .rect(cornerRadius: 10))
    }
}

/// How many are coming, in a line.
struct ComingCounts: View {
    let list: Coming
    let hasFailed: Bool
    @Environment(LiveHub.self) private var live

    var body: some View {
        let parts = [(list.count(.arrived, at: .scene), "on scene"), (list.count(.arrived, at: .station), "at station"), (list.count(.arrived, at: .some(nil)), "arrived"),
                     (list.count(.toScene), "to scene"), (list.count(.toStation), "to station"), (list.count(.notComing), "not coming")]
        let said = parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        TimelineView(.periodic(from: .now, by: 5)) { time in
            VStack(alignment: .leading, spacing: 2) {
                Text(said.isEmpty ? "No answers yet" : said.joined(separator: " · ")).font(.headline)
                if hasFailed || live.now(time.date).timeIntervalSince(list.asOf) > 30 { Text("As of \(list.asOf.clock)").font(.subheadline.bold()) }
            }
        }
    }
}

/// Everyone's answers for a call.
struct ComingSection: View {
    let list: Coming
    let isOld: Bool

    var body: some View {
        Section(title: list.isOpen ? "Members" : "Members, at the close") {
            if isOld { Text("As of \(list.asOf.clock)").font(.subheadline.bold()) }
            // (of those coming: 0 says nobody coming has it)
            if !list.qualCounts.isEmpty {
                Text(list.qualCounts.map { "\($0.coming) \($0.short)" + ($0.toStation > 0 ? " (\($0.toStation) to station)" : "") }.joined(separator: " · "))
                    .font(.headline)
                    .accessibilityLabel("Coming: " + list.qualCounts.map { "\($0.coming) \($0.name)" + ($0.toStation > 0 ? ", \($0.toStation) to station" : "") }.joined(separator: "; "))
            }
            ForEach(list.answers) { answer in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        MemberName(member: answer.member)
                        if let rig = answer.rig { Label(list.isCrew(answer) ? "\(rig.name) · crew" : rig.name, systemImage: "truck.box.fill").font(.headline) }
                        if let place = answer.firehouse { Label(place.name, systemImage: "house.fill").font(.subheadline) }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(answer.title).font(.headline).foregroundStyle(answer.said == .notComing ? Color.quiet : .primary)
                        Text(answer.eta.map { "ETA \($0.clock)" } ?? answer.at.clock).font(.subheadline).monospacedDigit().foregroundStyle(.quiet)
                    }
                    // (the answer is never squeezed by a long name)
                    .layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A member's name, with their unit, callsign, rank and qualifications after it.
struct MemberName: View {
    let member: Member
    @Environment(LiveHub.self) private var live

    var body: some View {
        let isChief = live.isChief(member), after = member.after(isChief: isChief)
        var line = Text(member.name).font(.title3.bold())
        if !after.unit.isEmpty { line = Text("\(line)  \(Text(after.unit).font(.headline))") }
        if !after.callsign.isEmpty { line = Text("\(line)  \(Text(after.callsign).font(.subheadline).foregroundStyle(.quiet))") }
        if !after.titles.isEmpty {
            line = Text("\(line)  \(Text(after.titles.map(\.short).joined(separator: "\u{A0}· ")).font(.subheadline.bold()).foregroundStyle(.quiet))")
        }
        return line.accessibilityLabel(member.spoken(isChief: isChief))
    }
}

extension LiveHub {
    /// By the board: their unit is a chief officer's.
    func isChief(_ member: Member) -> Bool { units.contains { $0.kind == "chief" && $0.name == member.unit } }

    /// Someone for the map, a chief officer told apart.
    func marked(_ person: RigPerson) -> RigPerson {
        var person = person
        person.isChief = person.member.map(isChief) ?? false
        return person
    }
}

extension MyUnit {
    /// The fact about the unit, in a line. `spoken`: as VoiceOver reads it, "OOS" in words.
    func line(spoken: Bool = false) -> String {
        switch state {
        case "on": return String(localized: "\(name) is on the call")
        case "waiting": return String(localized: "\(name) isn't on the call yet")
        case "off": return String(localized: "\(name) was taken off the call")
        default: break
        }
        return switch why {
        case "no_location": String(localized: "Location isn't allowed, so \(name) isn't on the call")
        case "busy": String(localized: "\(name) is on another call")
        case "out_of_service": spoken ? String(localized: "\(name) is out of service") : String(localized: "\(name) is OOS")
        case "too_late": String(localized: "Your answer arrived too late for \(name)")
        case "call_over": String(localized: "The call is over")
        case "removed": String(localized: "\(name) was taken off the call")
        default: String(localized: "\(name) isn't on the call")
        }
    }
}

private extension Answer {
    var title: String {
        switch (said, place) {
        case (.arrived, .station): "At station"
        case (.arrived, .scene): "On scene"
        case (let said?, _): said.title
        case (nil, _): "Answered"
        }
    }
}

extension Statement.Answer {
    var title: String {
        switch self {
        case .toStation: "To station"
        case .toScene: "To scene"
        case .arrived: "Arrived"
        case .notComing: "Not coming"
        }
    }

    var symbol: String {
        switch self {
        case .toStation: "house.fill"
        case .toScene: "flame.fill"
        case .arrived: "mappin.circle.fill"
        case .notComing: "xmark"
        }
    }

    var color: Color { self == .notComing ? Color(white: 0.32) : .good }
}
