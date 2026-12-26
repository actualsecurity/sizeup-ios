import SizeUpKit
import SwiftUI

/// The person's own answer for a call: one tap, and one tap to change it.
struct MyAnswer: View {
    let call: SizeUp.ID
    /// Answered, and asking for the buttons again.
    @Binding var isChanging: Bool
    @Environment(Crew.self) private var crew
    @Environment(LockScreen.self) private var lock
    @Environment(Route.self) private var route

    /// A driver or an officer going to the station says which rig too.
    private var isAskedForRig: Bool { crew.coming[call]?.rigChoice != nil }
    private var isUnsent: Bool { crew.unsent(.call(call)) != nil }

    /// They have just moved: see `SizeUpScreen`.
    let isSettling: Bool
    let settle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let mine = crew.mine(call), !isChanging {
                answered(mine)
            } else {
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow { choice(.toStation); choice(.toScene) }
                    GridRow { choice(.arrived); choice(.notComing) }
                }
                // (the banner says what to do about it)
                if isUnsent { Text(sending).font(.headline).foregroundStyle(crew.isStuck ? Color.primary : .quiet) }
            }
            if isAskedForRig, crew.mine(call) == .toStation { rigButton }
        }
        .disabled(isSettling)
        .onAppear(perform: settle)
        // (the buttons come back where the one line was: its answer was not taken, or "Change" was tapped)
        .onChange(of: crew.mine(call) == nil) { _, isGone in if isGone { settle() } }
        .onChange(of: isChanging) { _, isChanging in if isChanging { settle() } }
    }

    private var sending: String { crew.isStuck ? String(localized: "Not sent yet") : String(localized: "Sending") }

    /// Once answered, one line.
    private func answered(_ answer: Statement.Answer) -> some View {
        let isSent = !isUnsent
        return HStack(spacing: 8) {
            Label(isSent ? answer.title : "\(answer.title) · \(sending)", systemImage: isSent ? "checkmark.circle.fill" : "arrow.up.circle")
                .font(.headline)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .foregroundStyle(isSent ? .white : .primary)
                .background(isSent ? answer.color : Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(answer.color, lineWidth: 3) }
                .accessibilityLabel(isSent ? "Your answer: \(answer.title)" : "Your answer: \(answer.title). \(sending)")
            Button { isChanging = true } label: {
                Text("Change").font(.headline).padding(.horizontal, 16).frame(minHeight: 52)
                    .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows the answers again")
        }
    }

    private var rigButton: some View {
        let name = crew.gettingName(call)
        return Button { route.sheet = .rigs(call) } label: {
            HStack {
                Label(name ?? "Choose a rig", systemImage: "truck.box.fill").multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.headline)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name.map { "Your rig: \($0)" } ?? "Choose a rig")
    }

    private func choice(_ answer: Statement.Answer) -> some View {
        let isMine = crew.mine(call) == answer
        return Button {
            let asksRig = answer == .toStation && isAskedForRig
            // (said at once: closing the question, or a phone put away, never costs the answer. Said again, it would lose the rig)
            if !(asksRig && isMine) {
                crew.say(.answer(answer, call: call))
                lock.answered(answer, to: call)
            }
            if asksRig { route.sheet = .rigs(call) }
            isChanging = false
        } label: {
            // (filled only once the hub has it)
            Label(answer.title, systemImage: isMine ? (isUnsent ? "arrow.up.circle" : "checkmark.circle.fill") : answer.symbol)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(isMine && !isUnsent ? .white : .primary)
                .background(isMine && !isUnsent ? answer.color : Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
                .overlay { if isMine { RoundedRectangle(cornerRadius: 12).strokeBorder(answer.color, lineWidth: 3) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isMine ? .isSelected : [])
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
                        if !answer.member.callsign.isEmpty { Text(answer.member.callsign).font(.subheadline).foregroundStyle(.quiet) }
                        if let rig = answer.rig { Label(rig.name, systemImage: "truck.box.fill").font(.headline) }
                        if let place = answer.firehouse { Label(place.name, systemImage: "house.fill").font(.subheadline) }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(answer.title).font(.headline).foregroundStyle(answer.said == .notComing ? Color.quiet : .primary)
                        Text(answer.eta.map { "ETA \($0.clock)" } ?? answer.at.clock).font(.subheadline).monospacedDigit().foregroundStyle(.quiet)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A member's name, with their rank and qualifications beside it.
struct MemberName: View {
    let member: Member

    var body: some View {
        Text("\(Text(member.name).font(.title3.bold()))  \(Text(member.titles.map(\.short).joined(separator: " · ")).font(.subheadline.bold()).foregroundStyle(.quiet))")
            .accessibilityLabel(([member.name] + member.titles.map(\.name)).joined(separator: ", "))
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
