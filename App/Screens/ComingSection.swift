import SizeUpKit
import SwiftUI

/// The person's own answer for a call: one tap, and one tap to change it.
struct MyAnswer: View {
    let call: SizeUp.ID
    @Environment(Crew.self) private var crew
    @Environment(LockScreen.self) private var lock
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route

    /// A driver or an officer going to the station says which rig too.
    private var isAskedForRig: Bool { crew.coming[call]?.rigChoice != nil }
    private var isUnsent: Bool { crew.unsent(.call(call)) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow { choice(.toStation); choice(.toScene) }
                GridRow { choice(.arrived); choice(.notComing) }
            }
            if isAskedForRig, crew.mine(call) == .toStation { rigButton }
            // (the banner says what to do about it)
            if isUnsent { Text(crew.isStuck ? "Not sent yet" : "Sending").font(.headline).foregroundStyle(crew.isStuck ? Color.primary : .quiet) }
            if let list = crew.coming[call] { Counts(list: list, hasFailed: crew.comingFailure[call] != nil) }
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
                lock.answered(answer, to: call, isNotice: live.listed(call)?.isNotice == true)
            }
            if asksRig { route.sheet = .rigs(call) }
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
                        Text(one.person == crew.person ? "You" : one.name).font(.title3.bold())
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

private struct Counts: View {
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
            ForEach(list.answers) { answer in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(answer.member.name).font(.title3.bold())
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
