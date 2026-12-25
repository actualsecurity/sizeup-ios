import SizeUpKit
import SwiftUI

/// Under the list of calls, for whoever may warn of one: the way to do it, and then what became of it, with the cancel.
///
/// Without the permission there is nothing here.
struct IncomingBar: View {
    @Environment(IncomingButton.self) private var incoming
    @Environment(Route.self) private var route

    var body: some View {
        if let word = incoming.word {
            HStack(spacing: 12) {
                Button { route.sheet = .incoming } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Incoming call").font(.subheadline).foregroundStyle(.quiet)
                        Text(word.title).font(.headline).foregroundStyle(word.isBad ? Color.critical : .primary).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if incoming.canCancel {
                    Button { incoming.cancel() } label: { Text("Cancel").font(.title3.bold()).frame(minWidth: 88, minHeight: 44) }
                        .buttonStyle(.borderedProminent)
                } else if word.isOver {
                    Button { incoming.seen() } label: { Text("OK").font(.title3.bold()).frame(minWidth: 56, minHeight: 44) }
                        .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal).padding(.vertical, 8)
            .background(.bar)
        } else if incoming.canSend {
            Button { route.sheet = .incoming } label: {
                Label("Incoming call", systemImage: "megaphone.fill").font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal).padding(.vertical, 8)
            .background(.bar)
        }
    }
}

/// Says what goes to whom, sends it on a held press, and then shows what the hub says.
struct IncomingScreen: View {
    @Environment(IncomingButton.self) private var incoming
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss
    /// Asked to warn of a further call, past the one shown.
    @State private var isAnother = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    let word = incoming.word
                    if let word, !isAnother { status(word) }
                    if incoming.canSend, isAnother || word == nil || word?.isOver == true && word?.allowsAnother == false { send }
                }
                .padding()
            }
            .safeAreaInset(edge: .top, spacing: 0) { Banners() }
            .navigationTitle("Incoming call").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.tint(.primary) } }
        }
        .onDisappear { if incoming.word?.isOver == true { incoming.seen() } }
    }

    @ViewBuilder private func status(_ word: IncomingButton.Word) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(word.title).font(.title.bold()).foregroundStyle(word.isBad ? Color.critical : .primary)
            if let detail = word.detail { Text(detail).font(.title3) }
        }
        .accessibilityElement(children: .combine)
        if case .callIsIn(let page) = word, let call = page.callID {
            Button { route.go(toCall: call) } label: { Text("Open the call").frame(maxWidth: .infinity, minHeight: 48) }
                .buttonStyle(.borderedProminent).font(.title3.bold())
        }
        if incoming.canCancel {
            Button { incoming.cancel() } label: { Text("Cancel").frame(maxWidth: .infinity, minHeight: 56) }
                .buttonStyle(.borderedProminent).font(.title2.bold())
        }
        if incoming.canSend, word.allowsAnother {
            Button { isAnother = true } label: { Text("Another call").frame(maxWidth: .infinity, minHeight: 48) }
                .buttonStyle(.bordered).font(.title3.bold())
        }
    }

    @ViewBuilder private var send: some View {
        let others = incoming.others
        let isFurther = isAnother || others != nil
        VStack(alignment: .leading, spacing: 8) {
            if let others, let at = others.pressedAt { Text("\(others.sender) sent one at \(at.clock).").font(.title3.bold()) }
            if incoming.isPhoneRinging { Text("The station phone is ringing.").font(.title3.bold()) }
            Text(isFurther ? "Warns every active member with the app that another call is coming."
                           : "Warns every active member with the app that a call is coming.").font(.title3)
        }
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let wait = incoming.waitUntil.map { Int($0.timeIntervalSince(tick.date).rounded(.up)) } ?? 0
            HoldButton(title: wait > 0 ? "Wait \(wait) s" : isFurther ? "Hold to send another" : "Hold to send",
                       spoken: wait > 0 ? "Wait \(wait) s" : isFurther ? "Send another incoming call" : "Send incoming call") {
                incoming.press(isAnotherCall: isFurther)
                isAnother = false
            }
            .disabled(wait > 0)
        }
    }
}

/// Sends only when held for a second, so that a pocket or a bumped screen sends nothing. VoiceOver presses it as any button.
private struct HoldButton: View {
    let title: String
    let spoken: String
    let action: () -> Void
    @State private var isHeld = false
    @State private var sent = 0
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text(title)
            .font(.title.bold())
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal)
            .frame(maxWidth: .infinity, minHeight: 120)
            .background(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Color.deepRed
                    Color.black.opacity(0.35)
                        .scaleEffect(x: isHeld ? 1 : 0, anchor: .leading)
                        .animation(isHeld ? .linear(duration: 1) : .default, value: isHeld)
                }
            }
            .clipShape(.rect(cornerRadius: 20))
            .opacity(isEnabled ? 1 : 0.6)
            .onLongPressGesture(minimumDuration: 1, maximumDistance: 30) { fire() } onPressingChanged: { isHeld = $0 }
            .sensoryFeedback(.impact(weight: .heavy), trigger: sent)
            .accessibilityElement()
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if isEnabled { fire() } }
    }

    private func fire() {
        sent += 1
        action()
    }
}

private extension Color {
    /// Dark enough for white words, by day and by night.
    static let deepRed = Color(red: 0.70, green: 0.05, blue: 0.16)
}

private extension PreAlert {
    var sender: String { by.flatMap { $0.isEmpty ? nil : $0 } ?? "Someone" }
}

private extension IncomingButton.Word {
    var title: String {
        switch self {
        case .sending: "Sending…"
        case .noAnswer: "No answer. It may not have been sent."
        case .canceling: "Canceling…"
        case .sent(let page):
            switch page.phones {
            case .sent(let count): count.map { "Sent to \($0) phones" } ?? "Sent"
            case .sending(let count): count.map { "Sending to \($0) phones" } ?? "Sending to phones"
            case .notSent: "Not sent to phones"
            }
        case .alreadySent: "Nothing new sent"
        case .callIsIn: "The call is in"
        case .canceled: "Canceled"
        case .withdrawn: "Yours is canceled"
        case .dismissed: "Dismissed by dispatch"
        case .noCall: "No call came"
        case .notSent: "Not sent"
        case .notCanceled: "Not canceled"
        }
    }

    var detail: String? {
        switch self {
        case .noAnswer, .notCanceled: "Use the radio or the phone."
        case .canceling: "Not confirmed yet."
        case .sent(let page): page.phones == .notSent ? "Use the radio or the phone." : page.pressedAt.map { "You sent it at \($0.clock)." }
        case .alreadySent(let page): page.pressedAt.map { "\(page.sender) sent one at \($0.clock)." }
        case .withdrawn: "Still open: the station phone rang."
        case .notSent(.tooLate), .notSent(.unavailable): "Use the radio or the phone."
        case .notSent(.justCanceled): "Just canceled. Wait, then send again."
        case .notSent(.notAllowed): "You can't send this. Use the radio or the phone."
        case .callIsIn, .canceled, .dismissed, .noCall, .sending: nil
        }
    }

    var isBad: Bool {
        switch self {
        case .noAnswer, .notSent, .notCanceled: true
        case .sent(let page): page.phones == .notSent
        default: false
        }
    }

    /// Nothing more will come of it.
    var isOver: Bool {
        switch self {
        case .canceled, .withdrawn, .dismissed, .noCall, .notSent, .notCanceled, .callIsIn, .alreadySent: true
        case .sending, .noAnswer, .canceling, .sent: false
        }
    }

    /// A further call can be warned of past this.
    var allowsAnother: Bool {
        switch self {
        case .sent, .alreadySent, .callIsIn, .withdrawn: true
        default: false
        }
    }
}
