import AppIntents
import SizeUpKit

// The same actions for Apple's Shortcuts app and Siri. Each says what it did, and fails with a plain sentence rather
// than answer what it can't tell. There is none for the incoming call: that stays a button held in the app.

/// Shortcuts and Siri run in this same app, on screen or not, and use what it uses. Set as the app is made.
/// (Not `@Dependency`: that stops the app when a test runs a `perform()` itself.)
@MainActor enum InApp {
    static var actions: QuickActions!
    static var route: Route!
    /// Brings the lock screen card up to date with what was just sent.
    static var card: @MainActor () async -> Void = {}
}

struct NewestCallIntent: AppIntent {
    static let title: LocalizedStringResource = "Newest call"
    static let description = IntentDescription("Opens the newest open call.")
    static let openAppWhenRun = true
    // (it shows the call)
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let done = await InApp.actions.run(.newestCall)
        switch done {
        case .newest(let call):
            InApp.route.linked = call.id
            return .result(dialog: "\(call.spoken)")
        case .noOpenCalls: return .result(dialog: "No open calls")
        default: throw CouldNot(done)
        }
    }
}

struct IsThereAnOpenCallIntent: AppIntent {
    static let title: LocalizedStringResource = "Is there an open call?"
    static let description = IntentDescription("Yes or no, for a shortcut that does something only during a call.")
    static let openAppWhenRun = false
    // (also from a locked phone: the sign-in can be read once it has been unlocked since its restart)
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        let done = await InApp.actions.run(.newestCall)
        switch done {
        // (no kind or address: this answers on a locked phone, and iOS can't be relied on to say whether it is)
        case .newest: return .result(value: true, dialog: "Yes")
        case .noOpenCalls: return .result(value: false, dialog: "No open calls")
        default: throw CouldNot(done)
        }
    }
}

struct OnDutyIntent: AppIntent {
    static let title: LocalizedStringResource = "Go on duty"
    static let description = IntentDescription("Puts you on duty for 24 hours.")
    static let openAppWhenRun = false
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try await .result(dialog: InApp.actions.duty(.onDuty))
    }
}

struct OffDutyIntent: AppIntent {
    static let title: LocalizedStringResource = "Go off duty"
    static let description = IntentDescription("Takes you off duty.")
    static let openAppWhenRun = false
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        try await .result(dialog: InApp.actions.duty(.offDuty))
    }
}

// The answers an automation may send, for the one call of ours from the last half hour (`AutoAnswer`). They never
// replace an answer given by hand, and the phone shows what was sent, with Undo. They work on a locked phone, as an
// automation runs on one.

enum GoingTo: String, AppEnum {
    case station, scene
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Going to"
    static let caseDisplayRepresentations: [GoingTo: DisplayRepresentation] = [.station: "Station", .scene: "Scene"]
}

struct ComingIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell them I'm coming"
    static let description = IntentDescription("Answers the newest call of ours: to station, or to scene.")
    static let openAppWhenRun = false
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Parameter(title: "To", default: .station) var to: GoingTo
    /// Asked only when it could be for two calls.
    @Parameter(title: "Call") var call: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let done = await InApp.actions.answer(to == .station ? .toStation : .toScene, chosen: call)
        if case .answered(.sent, _, _) = done { await InApp.card() }
        if case .which(let calls) = done, call == nil { throw $call.needsDisambiguationError(among: calls, dialog: "Which call?") }
        return try .result(dialog: done.answerDialog())
    }
}

struct ArrivedIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell them I've arrived"
    static let description = IntentDescription("Answers our call: arrived.")
    static let openAppWhenRun = false
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Parameter(title: "Call") var call: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let done = await InApp.actions.answer(.arrived, chosen: call)
        if case .answered(.sent, _, _) = done { await InApp.card() }
        if case .which(let calls) = done, call == nil { throw $call.needsDisambiguationError(among: calls, dialog: "Which call?") }
        return try .result(dialog: done.answerDialog())
    }
}

private extension QuickActions.Done {
    /// Thrown when it wasn't sent, so that a shortcut doesn't go on as if it were.
    func answerDialog() throws -> IntentDialog {
        // (without the call: it may be said aloud on a locked phone; the notification has it)
        if case .answered(.sent, _, _) = self { return "\(Said(self)?.sentence ?? "")" }
        throw CouldNot(self)
    }
}

/// Ready without setting anything up: in the Shortcuts app, for Siri and on the Action button.
struct SizeupShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewestCallIntent(), phrases: ["Newest call in \(.applicationName)", "Show the newest \(.applicationName) call"],
                    shortTitle: "Newest call", systemImageName: "flame.fill")
        AppShortcut(intent: IsThereAnOpenCallIntent(), phrases: ["Is there an open call in \(.applicationName)", "Any \(.applicationName) calls"],
                    shortTitle: "Open call?", systemImageName: "questionmark.circle")
        AppShortcut(intent: OnDutyIntent(), phrases: ["Go on duty in \(.applicationName)", "\(.applicationName) on duty"],
                    shortTitle: "Go on duty", systemImageName: "person.fill.checkmark")
        AppShortcut(intent: OffDutyIntent(), phrases: ["Go off duty in \(.applicationName)", "\(.applicationName) off duty"],
                    shortTitle: "Go off duty", systemImageName: "person.fill.xmark")
        AppShortcut(intent: ComingIntent(), phrases: ["Tell \(.applicationName) I'm coming", "\(.applicationName) I'm coming"],
                    shortTitle: "I'm coming", systemImageName: "figure.run")
        AppShortcut(intent: ArrivedIntent(), phrases: ["Tell \(.applicationName) I've arrived", "\(.applicationName) I've arrived"],
                    shortTitle: "I've arrived", systemImageName: "mappin.and.ellipse")
    }
}

/// Why it wasn't done, as Shortcuts and Siri show it. A shortcut stops here.
private struct CouldNot: Error, CustomLocalizedStringResourceConvertible {
    let localizedStringResource: LocalizedStringResource

    init(sentence: String) { localizedStringResource = "\(sentence)" }

    init(_ done: QuickActions.Done) {
        localizedStringResource = "\(Said(done)?.sentence ?? "Couldn't do that")"
    }
}

private extension QuickActions {
    /// What was done to the duty. Thrown when it wasn't, so that a shortcut doesn't go on as if it were.
    func duty(_ action: QuickAction) async throws -> IntentDialog {
        let done = await run(action)
        switch done {
        case .onDuty, .offDuty: return "\(Said(done)?.sentence ?? "")"
        // (it goes later by itself, `SignalWatch`: not after a force-quit, so no more is promised than that)
        case .dutyNotSent(_, let why):
            guard let why, why != .unreachable else { throw CouldNot(sentence: "Not sent yet. It goes when you have signal.") }
            throw CouldNot(sentence: "Not sent yet. \(why.title). It goes by itself.")
        default: throw CouldNot(done)
        }
    }
}

private extension QuickActions.Call {
    var spoken: String { "\(detail.isEmpty ? kind : "\(kind), \(detail)"), \(address)" }
}
