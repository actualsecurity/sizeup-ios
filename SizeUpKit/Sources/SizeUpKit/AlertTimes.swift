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

/// What is told of one send: the times by this phone's clock, nil for one not known or told before.
public struct AlertTime: Hashable, Sendable {
    public let send: AlertSend
    public var received, delivered: TimeInterval?

    public init(_ send: AlertSend, received: TimeInterval? = nil, delivered: TimeInterval? = nil) {
        (self.send, self.received, self.delivered) = (send, received, delivered)
    }
}

public protocol AlertTimesHub: Sendable {
    /// This phone's clock less the hub's; nil until the hub has said its time.
    var clockOffset: TimeInterval? { get }
    func takesAlertTimes() async throws(HubFailure) -> Bool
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

    public func takesAlertTimes() async throws(HubFailure) -> Bool {
        switch try await reaching({ try await api.getMeta() }) {
        case .ok(let ok): return try reading { try ok.body.json }.features.additionalProperties["alert_times"] == true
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
        var received, delivered: TimeInterval?
        var toldReceived = false, toldDelivered = false

        /// What the hub hasn't been told; nil for nothing new.
        var news: AlertTime? {
            let new = AlertTime(send, received: toldReceived ? nil : received, delivered: toldDelivered ? nil : delivered)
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
    /// The hub has said it takes them, until then.
    private var takenUntil = Date.distantPast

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
            let times = Array(kept.entries.filter { !isOld($0.send) }.compactMap(\.news).prefix(Self.batch))
            guard !times.isEmpty else { return }
            let note = RetryNote(), isAsking = now() >= takenUntil
            do throws(HubFailure) {
                let isTaken = try await RetryNote.$current.withValue(note) { await Self.tell(hub, times, offset, asking: isAsking) }.get()
                guard person == era else { return }
                retries = Retries()
                if isTaken {
                    if isAsking { takenUntil = now().addingTimeInterval(Self.quiet) }
                    told(times)
                } else {
                    // (dropped, all of it)
                    told(kept.entries.compactMap(\.news))
                    kept.quietUntil = now().addingTimeInterval(Self.quiet)
                    takenUntil = .distantPast
                }
                save()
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

    /// `asking`: first whether the hub takes them at all. False: it doesn't.
    private nonisolated static func tell(_ hub: any AlertTimesHub, _ times: [AlertTime], _ offset: TimeInterval,
                                         asking: Bool) async -> Result<Bool, HubFailure> {
        do throws(HubFailure) {
            if asking, try await !hub.takesAlertTimes() { return .success(false) }
            return .success(try await hub.report(times, clockOffset: offset))
        } catch { return .failure(error) }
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
