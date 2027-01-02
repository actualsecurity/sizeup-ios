import SizeUpKit
import SwiftUI
import UIKit
import UserNotifications

/// The alerts this phone gets, whether it may sound them, and the one that was tapped.
@Observable @MainActor
final class Alerts: NSObject {
    /// What iOS lets the app do; nil until it has been asked.
    private(set) var permission: Permission?
    /// iOS doesn't let the app run off screen: switched off for this app or the phone, or by Low Power Mode.
    private(set) var isRefreshOff = false
    /// The alert someone tapped, until the app has gone to it.
    var tapped: PushAlert?
    /// Told of a tap on one of the hub's alerts, with iOS's own date on it: kept for how long it took (`AlertTimes`).
    @ObservationIgnored var onTimed: @MainActor (AlertSend, Date) -> Void = { _, _ in }
    /// Told of one of the hub's alerts that iOS shows with the app open, with when it was handed over (`AlertTimes`).
    @ObservationIgnored var onPresented: @MainActor (AlertSend, Date) -> Void = { _, _ in }
    /// Told as an alert comes in with the app open, before it sounds.
    @ObservationIgnored var onArrival: @MainActor () -> Void = {}
    /// An answer tapped on the alert itself. Returns once it is at the hub, or the person knows that it isn't.
    @ObservationIgnored var onAnswer: @MainActor (Statement.Answer, SizeUp.ID) async -> Void = { _, _ in }
    /// Undo tapped under the word of an automation's answer. Returns once the hub has it, or it waits.
    @ObservationIgnored var onUndo: @MainActor (SizeUp.ID) async -> Void = { _ in }
    /// That word itself tapped.
    @ObservationIgnored var onCall: @MainActor (SizeUp.ID) -> Void = { _ in }
    @ObservationIgnored var onAcknowledge: @MainActor (SizeUp.ID) async -> Void = { _ in }
    @ObservationIgnored var onNotInRig: @MainActor () async -> Void = {}
    /// "Are you in the rig?", answered on the notification itself.
    @ObservationIgnored var onRigAnswer: @MainActor (Bool) async -> Void = { _ in }
    /// The last one tapped.
    private var opened: PushAlert?
    /// The last alert about each call: what is known of it when the hub can't be reached.
    private(set) var about: [SizeUp.ID: PushAlert] = [:]

    struct Permission: Equatable {
        /// Nobody has been asked yet, or not for critical alerts: iOS shows each question once only.
        let isUnasked: Bool
        let isOn, hasSound: Bool
        /// As a banner and on the lock screen.
        let isShown: Bool
        /// iOS may keep them for its Scheduled Summary.
        let isSummarized: Bool
        /// Through a Focus, unless that Focus says otherwise: the app can't tell.
        let isTimeSensitive: Bool
        /// As the hub words them.
        let status: AlertPhone.Permission, critical: AlertPhone.Critical
        /// Through the mute switch and every Focus.
        var isCritical: Bool { critical == .authorized }
    }

    /// Whether this build carries Apple's Critical Alerts entitlement. A build without it may not even ask.
    nonisolated static let mayBeCritical = Bundle.main.object(forInfoDictionaryKey: "SizeupCriticalAlerts") as? Bool ?? false

    private let center = UNUserNotificationCenter.current()

    /// Made as the app starts: a tap that starts the app is told to the delegate right away.
    override init() {
        super.init()
        center.delegate = self
        center.setNotificationCategories([Self.answers, Self.acknowledging, AutoNotice.category, ShownNotice.category, AskNotice.category])
    }

    /// The answers the hub's alert of an open call offers (`aps.category`). They work on a locked phone and an Apple Watch:
    /// a responder in a hurry doesn't unlock first, and can change the answer in the app.
    private static var answers: UNNotificationCategory {
        let actions = [Statement.Answer.toStation, .toScene, .notComing].map {
            UNNotificationAction(identifier: $0.rawValue, title: $0.title, options: [], icon: UNNotificationActionIcon(systemImageName: $0.symbol))
        }
        return UNNotificationCategory(identifier: "call", actions: actions, intentIdentifiers: [])
    }

    /// What the alert of a notice offers instead: one button, and it is no answer.
    private static var acknowledging: UNNotificationCategory {
        let action = UNNotificationAction(identifier: acknowledge, title: "Acknowledge", options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        return UNNotificationCategory(identifier: "notice", actions: [action], intentIdentifiers: [])
    }

    private nonisolated static let acknowledge = "acknowledge"

    func readPermission() async {
        isRefreshOff = UIApplication.shared.backgroundRefreshStatus != .available
        let settings = await center.notificationSettings()
        let isCritical = settings.criticalAlertSetting == .enabled
        // (someone who allowed alerts in a version before Apple's approval has never been asked for critical ones)
        let isCriticalUnasked = Self.mayBeCritical && settings.criticalAlertSetting == .notSupported
        let status: AlertPhone.Permission = switch settings.authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .provisional: .provisional
        default: .authorized
        }
        let critical: AlertPhone.Critical = switch settings.criticalAlertSetting {
        case .enabled: .authorized
        case .disabled: .denied
        default: Self.mayBeCritical ? .notDetermined : .notSupported
        }
        permission = Permission(isUnasked: settings.authorizationStatus == .notDetermined || settings.authorizationStatus == .authorized && isCriticalUnasked,
                                isOn: settings.authorizationStatus == .authorized, hasSound: settings.soundSetting == .enabled || isCritical,
                                isShown: settings.alertSetting == .enabled && settings.alertStyle != .none && settings.lockScreenSetting == .enabled,
                                isSummarized: settings.scheduledDeliverySetting == .enabled,
                                isTimeSensitive: settings.timeSensitiveSetting == .enabled,
                                status: status, critical: critical)
    }

    /// The hub's alerts still in Notification Center, each with iOS's own date on it.
    nonisolated static func delivered() async -> [(AlertSend, Date)] {
        await UNUserNotificationCenter.current().deliveredNotifications().compactMap { notification in
            AlertSend(userInfo: notification.request.content.userInfo).map { ($0, notification.date) }
        }
    }

    /// Signed out: what the alerts said goes, on the lock screen too. All but the one that opened the app, if it isn't
    /// old, when it was the hub that ended the sign-in: someone may be on their way to it.
    func forget(keepingTapped: Bool) {
        tapped = keepingTapped ? opened.flatMap { $0.expires > .now ? $0 : nil } : nil
        (opened, about) = (nil, [:])
        // (the live radio's own word that it stopped stays too: it is said as the sign-in ends)
        Self.removeForSignOut()
    }

    /// All but the word that something the person said didn't get there.
    private nonisolated static func removeForSignOut() {
        Task {
            let delivered = await UNUserNotificationCenter.current().deliveredNotifications().map(\.request.identifier)
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Crew.Phone.goingAtSignOut(delivered).filter { $0 != LivePlayer.notice })
        }
    }

    func ask() async {
        _ = try? await center.requestAuthorization(options: Self.mayBeCritical ? [.alert, .sound, .criticalAlert] : [.alert, .sound])
        await readPermission()
    }

    /// Tells the person before they are signed out, although the app isn't opened. Nil: nothing to tell.
    func warn(before ends: Date?) {
        center.removePendingNotificationRequests(withIdentifiers: SignInWarning.allIDs)
        if ends.map({ !SignInWarning.isDue($0, now: .now) }) ?? true { center.removeDeliveredNotifications(withIdentifiers: SignInWarning.allIDs) }
        guard let ends else { return }
        for warning in SignInWarning.coming(before: ends, now: .now) {
            let content = UNMutableNotificationContent()
            content.title = warning.days == 0 ? "Signed out" : "Sign in again by \(SignInWarning.lastDay(before: ends).formatted(.dateTime.weekday(.wide).month().day()))"
            content.body = warning.days == 0 ? "This phone gets no calls or alerts until you sign in again." : "After that this phone gets no calls or alerts."
            content.sound = .default
            content.interruptionLevel = warning.days > 1 ? .active : .timeSensitive
            let trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: warning.at), repeats: false)
            center.add(UNNotificationRequest(identifier: warning.id, content: content, trigger: trigger))
        }
    }

    /// One alert from this phone to itself, as loud as this build can be. The hub has no part in it.
    func test(after seconds: TimeInterval = 5) async {
        let now = Date.now.timeIntervalSince1970
        await send(title: "TEST", body: "Test alert from this phone", facts: [
            "id": "test:\(Int(now))", "kind": "dispatch", "phase": "new", "at": now, "expires_at": now + 600, "test": true,
        ], after: seconds)
    }

    private func send(title: String, body: String, facts: [String: Any], after seconds: TimeInterval, isSilent: Bool = false) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // (`aps.category` as a push has it: the app knows a notice's alert by it)
        content.userInfo = ["sizeup": facts, "aps": ["category": facts["category"] as? String ?? ""]]
        content.categoryIdentifier = facts["category"] as? String ?? ""
        content.sound = isSilent ? nil : Self.mayBeCritical ? .defaultCriticalSound(withAudioVolume: 1) : .default
        content.interruptionLevel = Self.mayBeCritical ? .critical : .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: facts["id"] as? String ?? "", content: content, trigger: trigger))
    }

    #if DEBUG
    /// `SIZEUP_ALERT` in the scheme, the `sizeup` part of a push: it comes in as a notification soon after the start.
    func playDebugAlert() async {
        guard let text = ProcessInfo.processInfo.environment["SIZEUP_ALERT"],
              let facts = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        await ask()
        // `SIZEUP_ALERT_ASKED`: this file is made once iOS has its answer.
        if let asked = ProcessInfo.processInfo.environment["SIZEUP_ALERT_ASKED"] { FileManager.default.createFile(atPath: asked, contents: nil) }
        // `SIZEUP_ALERT_WHEN`: not before this file is there. A test makes it once what the alert has to get past is up.
        let cue = ProcessInfo.processInfo.environment["SIZEUP_ALERT_WHEN"]
        // (a task of its own: the wait outlasts whatever covers the screen that asked)
        Task {
            while let cue, !FileManager.default.fileExists(atPath: cue) { try? await Task.sleep(for: .milliseconds(200)) }
            // (`silent`: the Simulator plays through the Mac it runs on)
            await send(title: "Structure fire", body: "12 Example St", facts: facts, after: facts["after"] as? Double ?? 1, isSilent: facts["silent"] != nil)
        }
    }
    #endif

    private func open(_ alert: PushAlert) {
        onArrival()
        if let call = alert.callID, about[call].map({ alert.isNewer(than: $0) }) ?? true { about[call] = alert }
        tapped = alert
        opened = alert
    }
}

/// The moment more that iOS gives the app after it leaves the screen.
@MainActor private final class Awake {
    private var task = UIBackgroundTaskIdentifier.invalid

    func stay(until over: @escaping @MainActor () -> Void) {
        if task == .invalid { task = UIApplication.shared.beginBackgroundTask { MainActor.assumeIsolated(over) } }
    }

    func rest() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

extension Crew.Phone {
    /// This phone's own: a moment more after the app leaves the screen, and a word when that wasn't enough.
    static func this(waking signal: SignalWatch) -> Crew.Phone {
        let awake = Awake()
        return Crew.Phone(stayAwake: { awake.stay(until: $0) }, rest: { awake.rest() }, tellUnsent: {
            tell(Crew.Phone.notice, title: "Not recorded", body: "Your last answer or duty change wasn't recorded. Tell them another way.")
        }, takeBack: {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Crew.Phone.notice])
        }, tellWaiting: {
            tell(Crew.Phone.notice, title: "Not sent yet", body: "Your last answer or duty change is waiting. It goes when you have signal. If it's urgent, tell them another way.")
        }, tellClosed: {
            tell(Crew.Phone.notice, title: "Call is closed", body: "Your answer wasn't recorded.")
        }, wake: { signal.wait($0) }, tellCallNow: {
            tell("call-now", title: "Not acknowledged", body: "It is a call now. Open Sizeup to answer.")
        }, tellAcknowledgement: { word in
            switch word {
            case .closed: tell("ack-closed", title: "Not acknowledged", body: "The notice is closed.")
            case .waiting(let why):
                let body = switch why {
                case nil, .unreachable?: "It goes when you have signal."
                case .signInNeeded?, .accountInactive?: why.map { "\($0.title). \($0.advice)" } ?? ""
                case let why?: "\(why.title). It goes by itself."
                }
                tell("ack-waiting", title: "Not sent yet", body: body)
            case .sent: UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["ack-waiting"])
            }
        }, auto: { AutoNotice.tell($0) })
    }
}

/// The word of what a shortcut sent, or didn't, one per call. Shown with the app open too: the person didn't tap anything.
enum AutoNotice {
    static let call = "sizeupAutoCall", undo = "undo"

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: "auto", actions: [UNNotificationAction(identifier: undo, title: "Undo", options: [], icon: UNNotificationActionIcon(systemImageName: "arrow.uturn.backward"))],
                               intentIdentifiers: [])
    }

    @MainActor static func tell(_ news: AutoAnswer.News) {
        switch news {
        case .sent(let answer, let id, let line): post(id, "Sent: \(answer.title)", line, undo: true)
        case .waiting(let answer, let id, let line): post(id, "Not sent yet: \(answer.title)", "\(line)\nIt goes when you have signal.", undo: true)
        case .dropped(let why, let id, let line): post(id, "Not sent", [why.words, line].filter { !$0.isEmpty }.joined(separator: "\n"), undo: false)
        case .undone(let id), .byHand(let id):
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["auto-\(id)"])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["auto-\(id)"])
        case .undoWaiting(let id): post(id, "Undo not sent yet", "It goes when you have signal.", undo: false)
        case .notUndone(let why, let id): post(id, "Not undone", why.words, undo: false)
        }
    }

    private static func post(_ id: String, _ title: String, _ body: String, undo: Bool) {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (title, body)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = [call: id]
        if undo { content.categoryIdentifier = "auto" }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "auto-\(id)", content: content, trigger: nil))
    }
}

/// The rig this phone is in went to another call and its person with it (#1401). Without a sound: the call has its own
/// alert. "Not in the rig" works on a locked phone.
enum AlongNotice {
    private static let id = "rig-along"

    /// Nil: no longer in it, so the word of it goes too.
    @MainActor static func tell(_ along: RigAlong?) {
        let center = UNUserNotificationCenter.current()
        guard let along else { return center.removeDeliveredNotifications(withIdentifiers: [id]) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Responding with \(along.unit)")
        content.categoryIdentifier = "shown"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

/// "You're in <rig>": the hub has found this phone in the rig by itself (#1380). The button works on
/// a locked phone.
enum ShownNotice {
    static let notInRig = "notInRig"
    private static let id = "rig-shown"

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: "shown", actions: [no(notInRig)], intentIdentifiers: [])
    }

    static func no(_ identifier: String) -> UNNotificationAction {
        UNNotificationAction(identifier: identifier, title: "Not in the rig", options: [], icon: UNNotificationActionIcon(systemImageName: "xmark"))
    }

    /// Nil: no longer shown, so the word of it goes too. `isSilent`: with a hub that goes by the signs (#1482).
    @MainActor static func tell(_ rig: String?, isSilent: Bool) {
        let center = UNUserNotificationCenter.current()
        guard let rig else { return center.removeDeliveredNotifications(withIdentifiers: [id]) }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "You're in \(rig)")
        content.body = String(localized: "This phone gives its location during the call")
        if isSilent { content.userInfo = [quiet: true] } else {
            content.sound = .default
            content.interruptionLevel = .timeSensitive
        }
        content.categoryIdentifier = "shown"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

/// In a notification of the app's own that may not interrupt anything: with the app open it is only in the list.
private let quiet = "quiet"

/// "Are you in <rig>?", as the hub asks it (#1482). Without a sound, and both buttons work on a locked phone. The banner
/// asks the same.
enum AskNotice {
    static let yes = "rigYes", no = "rigNo"
    private static let id = "rig-ask"

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: "rigAsk", actions: [
            UNNotificationAction(identifier: yes, title: "I'm in the rig", options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark")),
            ShownNotice.no(no),
        ], intentIdentifiers: [])
    }

    /// Nil: no longer asked, so it goes.
    @MainActor static func tell(_ ask: InRigAsk?) {
        let center = UNUserNotificationCenter.current()
        guard let ask else { return center.removeDeliveredNotifications(withIdentifiers: [id]) }
        let content = UNMutableNotificationContent()
        content.title = ask.isStill ? String(localized: "Still in \(ask.unit)?") : String(localized: "Are you in \(ask.unit)?")
        content.body = String(localized: "Your location isn't on the map.")
        content.userInfo = [quiet: true]
        content.categoryIdentifier = "rigAsk"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

extension IncomingButton.Phone {
    /// The same for the incoming-page button.
    static let this: IncomingButton.Phone = {
        let awake = Awake(), id = "incoming-unsent"
        return IncomingButton.Phone(stayAwake: { awake.stay(until: $0) }, rest: { awake.rest() }, tellUnsent: {
            tell(id, title: "Use the radio", body: "Your incoming call warning may not have gone out.")
        }, tellUncanceled: {
            tell(id, title: "Not canceled yet", body: "Use the radio.")
        }, takeBack: {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        })
    }()
}

/// Only off screen: on it, the screen says so.
@MainActor private func tell(_ id: String, title: String, body: String) {
    guard UIApplication.shared.applicationState != .active else { return }
    let content = UNMutableNotificationContent()
    (content.title, content.body) = (title, body)
    content.sound = .default
    content.interruptionLevel = .timeSensitive
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
}

extension Alerts: UNUserNotificationCenterDelegate {
    /// With the app open too: it may be on another call, or lying on a seat.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void) {
        let now = Date.now
        if notification.request.content.userInfo[quiet] != nil { return show(.list) }
        // (the banner and the sound before anything else)
        show([.banner, .list, .sound])
        // (the hub's own sends only: a notice this app made may carry an alert's facts)
        let isPushed = notification.request.trigger is UNPushNotificationTrigger
        let timed = isPushed ? AlertSend(userInfo: notification.request.content.userInfo) : nil
        MainActor.assumeIsolated {
            onArrival()
            if let timed { Task { onPresented(timed, now) } }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let content = response.notification.request.content
        let alert = PushAlert(title: content.title, body: content.body, userInfo: content.userInfo)
        let action = response.actionIdentifier
        let answer = Statement.Answer(rawValue: action)
        // (the app may be ended once this is called: not before the answer is at the hub)
        nonisolated(unsafe) let done = done
        let timed = AlertSend(userInfo: content.userInfo), date = response.notification.date
        // (UserNotifications calls this on the main thread)
        let ours = content.userInfo[AutoNotice.call] as? String, isUndo = response.actionIdentifier == AutoNotice.undo
        MainActor.assumeIsolated {
            // (noted in a turn of its own, after the call is opened or the answer is on its way: neither waits for it)
            defer { if let timed { Task { onTimed(timed, date) } } }
            if let ours {
                guard isUndo else {
                    onCall(ours)
                    return done()
                }
                Task {
                    await onUndo(ours)
                    done()
                }
                return
            }
            if action == ShownNotice.notInRig {
                Task {
                    await onNotInRig()
                    done()
                }
                return
            }
            if action == AskNotice.yes || action == AskNotice.no {
                Task {
                    await onRigAnswer(action == AskNotice.yes)
                    done()
                }
                return
            }
            if action == Self.acknowledge {
                guard let call = alert?.callID else { return done() }
                Task {
                    await onAcknowledge(call)
                    done()
                }
                return
            }
            guard let answer else {
                if let alert { open(alert) }
                return done()
            }
            guard let call = alert?.callID else { return done() }
            Task {
                await onAnswer(answer, call)
                done()
            }
        }
    }
}
