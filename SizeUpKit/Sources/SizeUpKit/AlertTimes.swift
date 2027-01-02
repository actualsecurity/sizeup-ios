import Foundation
import OpenAPIRuntime
import SizeUpAPI
import Synchronization

/// One send of an alert by the hub, as its payload names it (sizeup docs/mobile-api.md 4.3). Nothing of what it says.
public struct AlertSend: Hashable, Codable, Sendable {
    public let push: String
    public let rev: Int
    /// The hub's clock.
    public let sentAt: TimeInterval

    public init(push: String, rev: Int, sentAt: TimeInterval) { (self.push, self.rev, self.sentAt) = (push, rev, sentAt) }

    /// Nil for what isn't the hub's, from a hub that doesn't say when it sent, and for a drill or a test.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let facts = userInfo["sizeup"] as? [String: Any], let push = facts["id"] as? String, !push.isEmpty, push.count <= 64,
              let rev = facts["rev"] as? Int, rev >= 1, let sentAt = facts["sent_at"] as? Double,
              facts["drill"] as? Bool != true, facts["test"] as? Bool != true else { return nil }
        self.init(push: push, rev: rev, sentAt: sentAt)
    }
}

/// How this phone came to know an alert had arrived: iOS showing it with the app open, or waking the app for it. The two
/// don't mean the same, and the hub is told which (`received_by`).
public enum AlertArrival: String, Codable, Sendable {
    case screen, wake
}

/// What the hub takes of them: nothing; the times; or the times and how each arrival is known (`alert_arrivals`).
public enum AlertTimesTaken: Sendable {
    case none, times, arrivals
}

/// What is told of one send: the times by this phone's clock, nil for one not known or told before.
public struct AlertTime: Hashable, Sendable {
    public let send: AlertSend
    public var received, delivered: TimeInterval?
    /// How `received` is known; says nothing without one.
    public var receivedBy: AlertArrival

    public init(_ send: AlertSend, received: TimeInterval? = nil, delivered: TimeInterval? = nil, receivedBy: AlertArrival = .wake) {
        (self.send, self.received, self.delivered, self.receivedBy) = (send, received, delivered, receivedBy)
    }
}

public protocol AlertTimesHub: Sendable {
    /// This phone's clock less the hub's; nil until the hub has said its time.
    var clockOffset: TimeInterval? { get }
    func alertTimesTaken() async throws(HubFailure) -> AlertTimesTaken
    /// False: the hub won't have them, now or later.
    func report(_ times: [AlertTime], clockOffset: TimeInterval) async throws(HubFailure) -> Bool
}

/// The hub's clock as last heard with the list of calls.
final class HubClock: Sendable {
    private let kept = Mutex<TimeInterval?>(nil)
    var offset: TimeInterval? { kept.withLock { $0 } }

    /// The hub said `server` somewhere between the asking and the answer: taken as halfway.
    func heard(_ server: TimeInterval, asked: Date, answered: Date) {
        kept.withLock {
            // (a slow answer says little, and doesn't replace a quick one)
            if $0 != nil, answered.timeIntervalSince(asked) > 10 { return }
            $0 = (asked.timeIntervalSince1970 + answered.timeIntervalSince1970) / 2 - server
        }
    }
}

extension HubClient: AlertTimesHub {
    public var clockOffset: TimeInterval? { clock.offset }

    public func alertTimesTaken() async throws(HubFailure) -> AlertTimesTaken {
        switch try await reaching({ try await api.getMeta() }) {
        // (never `.arrivals` yet: `report` has no `received_by` to send until the spec with it is vendored, and a screen
        // time without it would pass for a wake-up. Then: `alert_arrivals` true gives `.arrivals`, and `report` sends it)
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["alert_times"] == true ? .times : .none
        case .default(let status, _): throw HubFailure(status: status)
        }
    }

    public func report(_ times: [AlertTime], clockOffset: TimeInterval) async throws(HubFailure) -> Bool {
        // (a time not known is sent as null: a number or nothing always fits the container)
        let body = Components.Schemas.AlertTimesWrite(clockOffset: clockOffset, items: times.map {
            .init(pushId: $0.send.push, rev: $0.send.rev, sentAt: $0.send.sentAt,
                  receivedAt: try! .init(unvalidatedValue: $0.received), deliveredAt: try! .init(unvalidatedValue: $0.delivered))
        })
        switch try await reaching({ try await api.putMyAlertTimes(body: .json(body)) }) {
        case .noContent: return true
        // (413: more than the hub reads. The same again would be no smaller)
        case .badRequest, .notFound, .default(413, _): return false
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .accountInactive
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}

/// Notes how long alerts took to reach this phone, and tells the hub when there is a moment (#1431).
///
/// Best effort: nothing waits for it, and what couldn't be told within a day is dropped.
@MainActor
public final class AlertTimes {
    struct Entry: Codable, Equatable {
        let send: AlertSend
        /// When iOS woke the app for it, and when it showed it with the app open.
        var received, shown, delivered: TimeInterval?
        var toldReceived = false, toldDelivered = false

        /// What the hub hasn't been told; nil for nothing new. `arrivals`: it takes the screen's time, which is then the
        /// one told where both are known. Else that one stays here, until the send is too old.
        func news(arrivals: Bool) -> AlertTime? {
            let screen = arrivals ? shown : nil
            // (one arrival for each send: the hub keeps the first it is told)
            let new = AlertTime(send, received: toldReceived ? nil : screen ?? received, delivered: toldDelivered ? nil : delivered,
                                receivedBy: screen == nil ? .wake : .screen)
            return new.received == nil && new.delivered == nil ? nil : new
        }
    }

    public struct Kept: Codable, Equatable, Sendable {
        var entries: [Entry] = []
        /// The hub doesn't want them: not asked again before this.
        var quietUntil: Date?
    }

    /// Older than this, a send is forgotten, told or not. Also why one still in Notification Center isn't told twice.
    static let limit: TimeInterval = 24 * 3600
    /// The most in one report (the hub reads 4096 bytes, and the client spreads its JSON over lines), and the most
    /// remembered.
    static let batch = 12, most = 100
    /// After the hub said no; and after an answer that can't be read.
    static let quiet: TimeInterval = 3600, pause: TimeInterval = 300

    private let hub: (any AlertTimesHub)?
    /// Nil for a local hub's made-up device: nothing outlives a run there.
    private let file: KeptFile<Kept>?
    private let now: () -> Date
    private let random: () -> Double
    private var kept = Kept()
    private var isLoaded = false
    private var isSending = false
    /// Counts the sign-outs: an answer from before one changes nothing.
    private var era = 0
    private var retries = Retries()
    private var notBefore = Date.distantPast
    /// The hub has said it takes them, until then; and whether how each arrival is known.
    private var takenUntil = Date.distantPast
    private var takesArrivals = false

    public convenience init(hub: (any AlertTimesHub)?, file: KeptFile<Kept>?) {
        self.init(hub: hub, file: file, now: { .now }, random: { .random(in: 0..<1) })
    }

    init(hub: (any AlertTimesHub)?, file: KeptFile<Kept>?, now: @escaping () -> Date, random: @escaping () -> Double = { 0 }) {
        (self.hub, self.file, self.now, self.random) = (hub, file, now, random)
    }

    /// iOS woke the app for this alert.
    public func woken(_ userInfo: [AnyHashable: Any], at time: Date) {
        guard (userInfo["aps"] as? [String: Any])?["content-available"] as? Int == 1, let send = AlertSend(userInfo: userInfo) else { return }
        keep([(send, time)], \.received)
    }

    /// iOS is showing this alert with the app open, and has handed it over just before: when it arrived, for every kind,
    /// those that don't wake the app too.
    public func presented(_ send: AlertSend, at time: Date) { keep([(send, time)], \.shown) }

    /// The alerts still in Notification Center, each with iOS's own date on it.
    public func saw(delivered: [(AlertSend, Date)]) { keep(delivered, \.delivered) }

    /// The same, from a reading that takes a while: nothing of it is noted if the phone was signed out meanwhile.
    public func saw(reading delivered: @MainActor () async -> [(AlertSend, Date)], isSignedIn: @MainActor () -> Bool) async {
        let person = era
        let seen = await delivered()
        guard person == era, isSignedIn() else { return }
        saw(delivered: seen)
    }

    /// The person tapped this alert, or a button on it. iOS takes it out of Notification Center then, so its date is
    /// taken from the tap: without it the alerts that were opened would be missing.
    public func tapped(_ send: AlertSend, delivered: Date) { saw(delivered: [(send, delivered)]) }

    private func keep(_ seen: [(AlertSend, Date)], _ time: WritableKeyPath<Entry, TimeInterval?>) {
        guard hub != nil, load() else { return }
        var entries = kept.entries
        for (send, date) in seen where !isOld(send) {
            var place = entries.firstIndex { $0.send == send }
            if place == nil {
                entries.append(Entry(send: send))
                place = entries.count - 1
            }
            guard let place else { continue }
            // (the first one stands)
            if entries[place][keyPath: time] == nil { entries[place][keyPath: time] = date.timeIntervalSince1970 }
        }
        entries.removeAll { isOld($0.send) }
        if entries.count > Self.most { entries = Array(entries.sorted { $0.send.sentAt < $1.send.sentAt }.suffix(Self.most)) }
        guard entries != kept.entries else { return }
        kept.entries = entries
        save()
    }

    private func isOld(_ send: AlertSend) -> Bool { now().timeIntervalSince1970 - (hub?.clockOffset ?? 0) - send.sentAt >= Self.limit }

    /// Tells the hub what is new, if it can be now. Nothing new: nothing is asked.
    public func send() async {
        guard let hub, !isSending, load() else { return }
        isSending = true
        defer { isSending = false }
        let person = era
        while !Task.isCancelled, let offset = hub.clockOffset, now() >= notBefore, kept.quietUntil.map({ now() >= $0 }) ?? true {
            let isAsking = now() >= takenUntil
            // (nothing new: nothing is asked. While it is to be asked, a screen's time may turn out to be wanted)
            guard !news(arrivals: isAsking || takesArrivals).isEmpty else { return }
            let note = RetryNote()
            do throws(HubFailure) {
                var arrivals = takesArrivals
                if isAsking {
                    let taken = try await RetryNote.$current.withValue(note) { await Self.ask(hub) }.get()
                    guard person == era else { return }
                    guard taken != .none else { return drop() }
                    arrivals = taken == .arrivals
                }
                let times = Array(news(arrivals: arrivals).prefix(Self.batch))
                var isTaken = true
                if !times.isEmpty {
                    isTaken = try await RetryNote.$current.withValue(note) { await Self.tell(hub, times, offset) }.get()
                    guard person == era else { return }
                }
                retries = Retries()
                guard isTaken else { return drop() }
                if isAsking { (takenUntil, takesArrivals) = (now().addingTimeInterval(Self.quiet), arrivals) }
                told(times)
                save()
                if times.isEmpty { return }
            } catch {
                // (cancelled: the app left the screen, or iOS's time ran out. That is no word on the hub)
                guard person == era, !Task.isCancelled else { return }
                if let wait = retries.wait(after: error, retryAfter: note.seconds, random: random()) {
                    notBefore = now().addingTimeInterval(TimeInterval(wait.components.seconds) + TimeInterval(wait.components.attoseconds) / 1e18)
                } else {
                    notBefore = now().addingTimeInterval(Self.pause)
                }
                return
            }
        }
    }

    private func news(arrivals: Bool) -> [AlertTime] { kept.entries.filter { !isOld($0.send) }.compactMap { $0.news(arrivals: arrivals) } }

    /// The hub won't have them: what is here is dropped, and it isn't asked again for a while.
    private func drop() {
        told(kept.entries.compactMap { $0.news(arrivals: true) })
        kept.quietUntil = now().addingTimeInterval(Self.quiet)
        takenUntil = .distantPast
        save()
    }

    private nonisolated static func ask(_ hub: any AlertTimesHub) async -> Result<AlertTimesTaken, HubFailure> {
        do throws(HubFailure) { return .success(try await hub.alertTimesTaken()) } catch { return .failure(error) }
    }

    private nonisolated static func tell(_ hub: any AlertTimesHub, _ times: [AlertTime], _ offset: TimeInterval) async -> Result<Bool, HubFailure> {
        do throws(HubFailure) { return .success(try await hub.report(times, clockOffset: offset)) } catch { return .failure(error) }
    }

    private func told(_ times: [AlertTime]) {
        for time in times {
            guard let place = kept.entries.firstIndex(where: { $0.send == time.send }) else { continue }
            // (only what went: a time noted meanwhile is still to go)
            if time.received != nil { kept.entries[place].toldReceived = true }
            if time.delivered != nil { kept.entries[place].toldDelivered = true }
        }
    }

    /// Signed out: nothing of it stays.
    public func forget() {
        era += 1
        (kept, isLoaded) = (Kept(), true)
        (retries, notBefore, takenUntil) = (Retries(), .distantPast, .distantPast)
        file?.remove()
    }

    /// False while the file can't be read (before the first unlock): that isn't "nothing", so nothing is written over it.
    private func load() -> Bool {
        guard !isLoaded else { return true }
        do {
            kept = try file?.read() ?? Kept()
            isLoaded = true
        } catch {}
        return isLoaded
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? file.write(kept)
    }
}
