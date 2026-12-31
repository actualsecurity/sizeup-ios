import Foundation
import Observation
import SizeUpAPI

/// One time the phone checked where it was for automatic duty, or automatic duty paused or resumed. No coordinates.
public struct Check: Codable, Equatable, Sendable, Identifiable {
    /// What had the app running.
    /// `circle`: an event of one. `record`: iOS's record of one, read where no event came.
    public enum Cause: String, Codable, Sendable { case circle, record, moved, alert, refresh, opened }
    /// Not a finding: automatic duty stopping for want of location (`missing`), or going on.
    public enum Event: String, Codable, Sendable { case paused, resumed }
    /// What came back where the finding was told to the hub.
    public enum Reply: String, Codable, Sendable { case taken, refused, failed }

    public enum Found: Codable, Equatable, Sendable {
        case inArea, outOfArea
        /// The firehouse's id.
        case at(String)

        init(_ report: Presence.Report) {
            if let house = report.at, !house.isEmpty { self = .at(house) } else { self = report.inside ? .inArea : .outOfArea }
        }

    }

    public let id: Int
    public let date: Date
    public let cause: Cause
    /// Nil: no new word of where the phone is.
    public internal(set) var found: Found?
    /// The hub took it.
    public internal(set) var isSent = false
    public internal(set) var event: Event?
    /// Nil: it was not told.
    public internal(set) var reply: Reply?
    /// The hub's word for why it was not taken, or "offline".
    public internal(set) var answer: String?
    /// What was missing then, in the hub's words: "always", "precise", "off", "refresh", "low_power". Kept as words, so
    /// that the app can note more than the hub knows yet.
    public internal(set) var missing: [String]?
    /// The app's version.
    public internal(set) var version: String?
    /// The hub has this check as it stands.
    var isUploaded: Bool?
}

/// A check as `PUT /me/area/checks` takes it: these keys and no other.
public struct CheckWire: Encodable, Equatable, Sendable {
    public let id: Int
    public let ageS: Double
    public let woke: String
    public let found: String
    public let at: String?
    public let told: String
    public let answer: String?
    public let missing: [String]?
    public let event: String?
    public let app: String

    enum CodingKeys: String, CodingKey { case id, ageS = "age_s", woke, found, at, told, answer, missing, event, app }

    /// The hub stores nothing older.
    static let oldest: TimeInterval = 7 * 86400
    /// In one request; and the hub reads no more than this many bytes of one.
    static let most = 20
    static let mostBytes = 4096
    /// What `missing` may say. Anything else would have the whole batch refused.
    static let known: Set<String> = ["always", "precise", "off", "refresh", "low_power"]
}

/// What the hub did with a batch. Thrown instead: it did not get there, and stays.
public enum CheckUpload: Sendable {
    case stored
    /// Refused for good (sharing off, another phone's turn, a body it won't read): not to be sent again.
    case dropped
    /// A hub from before (404): dropped, and not asked again until the next launch.
    case notServed
}

/// The last checks, newest first: a small queue for the hub, where an admin finds out why automatic duty didn't work.
/// Not shown in the app.
@Observable @MainActor
public final class CheckLog {
    public static let kept = 200
    public private(set) var items: [Check] = []
    @ObservationIgnored private let file: KeptFile<[Check]>
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private let now: () -> Date
    /// Told of each report the hub takes.
    @ObservationIgnored var taken: @MainActor (Presence.Report) -> Void = { _ in }
    /// The row of the wake under way: what is read of the records meanwhile is part of it.
    @ObservationIgnored private var open: Int?

    /// What is missing now, and the app's version: noted in each check.
    @ObservationIgnored public var missing: @MainActor () -> [String] = { [] }
    @ObservationIgnored public var version = "0"
    /// Takes up to 20 checks to the hub, oldest first. Nil without a hub: they wait.
    @ObservationIgnored public var toHub: (@MainActor ([CheckWire]) async throws(HubFailure) -> CheckUpload)?
    @ObservationIgnored private var isUploading = false
    @ObservationIgnored private var isNotServed = false
    /// Between two batches, in seconds: with the app not on screen, one then to a wake; with it in front, less. The hub
    /// counts every write of a phone together, and the checks never cost an answer, duty or area report its turn.
    @ObservationIgnored var apart: (behind: TimeInterval, inFront: TimeInterval) = (60, 5)
    @ObservationIgnored private var triedAt: Date?
    /// The hub was busy: nothing more until another wake.
    @ObservationIgnored private var isHeld = false

    /// The app's version as the checks carry it, "1.0.2 (45)", from the bundle's own words. The hub refuses a whole
    /// batch with any other shape.
    public nonisolated static func version(of info: [String: Any]?) -> String? {
        (info?["CFBundleShortVersionString"] as? String).map { "\($0) (\(info?["CFBundleVersion"] as? String ?? ""))" }
    }

    public init(file: URL, now: @escaping () -> Date = { .now }) {
        (self.file, self.now) = (KeptFile(file), now)
        load()
    }

    /// False before the first unlock: nothing is saved over what can't be read.
    @discardableResult private func load() -> Bool {
        if !isLoaded {
            do {
                items = try file.read() ?? []
                isLoaded = true
            } catch {}
        }
        return isLoaded
    }

    @discardableResult public func add(_ cause: Check.Cause, found: Check.Found? = nil) -> Int? {
        guard load() else { return nil }
        if cause == .record, let index = items.firstIndex(where: { $0.id == open }) {
            if !items[index].isSent { (items[index].found, items[index].isUploaded) = (found, nil) }
            save()
            return open
        }
        // A record and the wake or event that goes with it, moments apart, are one row.
        if let newest = items.first, newest.event == nil, newest.found == found, now().timeIntervalSince(newest.date) < 10 {
            if cause == .record && (newest.cause == .circle || newest.cause == .moved) { return newest.id }
            if newest.cause == .record && (cause == .circle || cause == .moved) {
                rename(cause)
                return newest.id
            }
        }
        return insert(cause, found: found)
    }

    @discardableResult private func insert(_ cause: Check.Cause, found: Check.Found?, event: Check.Event? = nil) -> Int {
        // (the hub replaces a check by its id: the count does not start over after the list was emptied)
        let id = items.first.map { $0.id + 1 } ?? max(1, Int(now().timeIntervalSince1970))
        let check = Check(id: id, date: now(), cause: cause, found: found, event: event,
                          missing: Optional(missing()).flatMap { $0.isEmpty ? nil : $0 }, version: version)
        items = Array(([check] + items).prefix(Self.kept))
        save()
        return id
    }

    /// Automatic duty paused or went on: noted with the wake under way, else as the app being opened.
    public func note(_ event: Check.Event) {
        guard load() else { return }
        insert(items.first { $0.id == open }?.cause ?? .opened, found: nil, event: event)
    }

    /// What a check under way came to, when it is known only at its end.
    public func found(_ found: Check.Found?, in id: Int?) {
        guard let found, let index = items.firstIndex(where: { $0.id == id }), !items[index].isSent else { return }
        (items[index].found, items[index].isUploaded) = (found, nil)
        save()
    }

    /// An event came for what was read from the record.
    func wasEvent() {
        if load(), items.first?.cause == .record { rename(.circle) }
    }

    private func rename(_ cause: Check.Cause) {
        let old = items[0]
        items[0] = Check(id: old.id, date: old.date, cause: cause, found: old.found, isSent: old.isSent, event: old.event,
                         reply: old.reply, answer: old.answer, missing: old.missing, version: old.version)
        save()
    }

    /// The hub took this: said of the newest check, where it is the one that found it.
    public func sent(_ report: Presence.Report) {
        taken(report)
        replied(.taken, to: report)
    }

    /// What came of telling the hub.
    func replied(_ reply: Check.Reply, answer: String? = nil, to report: Presence.Report) {
        guard load(), let index = items.firstIndex(where: { $0.event == nil }) else { return }
        let found = Check.Found(report), check = items[index]
        // (a later try that failed takes nothing back)
        guard !check.isSent, check.found == found || check.found == nil && now().timeIntervalSince(check.date) < 120 else { return }
        (items[index].found, items[index].isSent) = (found, reply == .taken)
        (items[index].reply, items[index].answer, items[index].isUploaded) = (reply, answer, nil)
        save()
    }

    /// One batch of those the hub doesn't have as they stand, the oldest, also those made without signal. What doesn't
    /// get there stays for another time. To be asked last of all a wake sends, and never before the area report.
    public func upload(inFront: Bool = false) async {
        guard load(), !isUploading, !isNotServed, let toHub, !(isHeld && inFront) else { return }
        if let triedAt, now().timeIntervalSince(triedAt) < (inFront ? apart.inFront : apart.behind) { return }
        isUploading = true
        defer { isUploading = false }
        while true {
            let time = now()
            var batch: [Check] = [], wires: [CheckWire] = []
            // (not the row of a wake still under way)
            for check in items.reversed() where check.isUploaded != true && check.id != open {
                // (too old for the hub: done with, and not sent)
                if time.timeIntervalSince(check.date) <= CheckWire.oldest {
                    let more = wires + [wire(check, at: time)]
                    guard more.count <= CheckWire.most, Self.bytes(more) <= CheckWire.mostBytes else { break }
                    wires = more
                }
                batch.append(check)
            }
            guard !batch.isEmpty else { return }
            var outcome = CheckUpload.stored
            if !wires.isEmpty {
                (triedAt, isHeld) = (time, false)
                do { outcome = try await toHub(wires) } catch {
                    isHeld = error == .busy
                    return
                }
            }
            if outcome == .notServed { isNotServed = true }
            // (only as they went: one changed meanwhile goes again, and an emptied list is another)
            for check in batch {
                if let index = items.firstIndex(where: { $0 == check }) { items[index].isUploaded = true }
            }
            save()
            // (nothing but what was too old: on to the next)
            guard wires.isEmpty else { return }
        }
    }

    /// The app is in front again: a wake of its own.
    public func cameToFront() { isHeld = false }

    /// The size of the body, written no more tightly than the generated client writes one.
    static func bytes(_ checks: [CheckWire]) -> Int {
        let coder = JSONEncoder()
        coder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? coder.encode(["checks": checks]).count) ?? .max
    }

    private func wire(_ check: Check, at time: Date) -> CheckWire {
        var house: String?
        let found: String
        switch check.found {
        case .at(let id): (found, house) = ("firehouse", id)
        case .inArea: found = "area"
        case .outOfArea: found = "outside"
        case nil: found = "unknown"
        }
        let told = check.reply?.rawValue ?? (isNoChange(check) ? "unchanged" : "not_sent")
        return CheckWire(id: check.id, ageS: max(0, time.timeIntervalSince(check.date).rounded()), woke: check.cause.rawValue, found: found, at: house,
                         told: told, answer: check.answer, missing: check.missing.map { $0.filter(CheckWire.known.contains) }.flatMap { $0.isEmpty ? nil : $0 },
                         event: check.event?.rawValue, app: String(check.version.map { $0.isEmpty ? "0" : $0 }?.prefix(32) ?? "0"))
    }

    /// A wake that has its own row begins and ends.
    public func begin(_ cause: Check.Cause) -> Int? {
        open = add(cause)
        return open
    }

    /// `report`: what the phone holds. A wake during which duty by itself stopped, and with nothing sent, leaves no row.
    public func end(_ id: Int?, _ report: Presence.Report?, isOn: Bool) {
        if open == id { open = nil }
        guard isOn else {
            if items.contains(where: { $0.id == id && !$0.isSent }) {
                items.removeAll { $0.id == id }
                save()
            }
            return
        }
        found(report.map(Check.Found.init), in: id)
    }

    /// Not sent because the hub has had just that.
    public func isNoChange(_ check: Check) -> Bool {
        !check.isSent && check.found != nil && items.first { $0.id < check.id && $0.isSent }?.found == check.found
    }

    /// Signed out, or automatic duty turned off.
    public func clear() {
        items = []
        isLoaded = true
        file.remove()
    }

    private func save() { try? file.write(items) }
}

extension HubClient {
    /// Takes checks to the hub. Thrown: not there (no signal, the hub busy), and the batch stays.
    public func send(checks: [CheckWire]) async throws(HubFailure) -> CheckUpload {
        let body: Components.Schemas.AreaChecksWrite
        // (a word the spec doesn't have: the hub would refuse it each time)
        do { body = try JSONDecoder().decode(Components.Schemas.AreaChecksWrite.self, from: JSONEncoder().encode(["checks": checks])) }
        catch { return .dropped }
        switch try await reaching({ try await api.putMyAreaChecks(body: .json(body)) }) {
        case .ok: return .stored
        case .badRequest, .conflict: return .dropped
        case .notFound: return .notServed
        case .unauthorized: throw .signInNeeded
        case .forbidden: throw .accountInactive
        case .tooManyRequests, .serviceUnavailable: throw .busy
        case .default(let status, _): throw HubFailure(status: status)
        }
    }
}

extension CheckLog {
    public func send(over client: HubClient) {
        toHub = { (batch: [CheckWire]) async throws(HubFailure) -> CheckUpload in try await client.send(checks: batch) }
    }
}

extension AreaSession {
    /// Whether or not the hub has had the area report: one that keeps failing is what the checks should show. Also while
    /// paused.
    public func upload(_ checks: CheckLog, inFront: Bool = false) async {
        guard isOn else { return }
        await checks.upload(inFront: inFront)
    }
}

/// The hub, with a note of what it took (`CheckLog`).
public struct CheckedHub: AreaHub {
    private let hub: any AreaHub
    private let log: CheckLog

    public init(_ hub: any AreaHub, log: CheckLog) { (self.hub, self.log) = (hub, log) }

    public func person() async throws(HubFailure) -> String? {
        do throws(HubFailure) { return try await hub.person() } catch { throw await ended(error) }
    }
    public func area() async throws(HubFailure) -> AreaState {
        do throws(HubFailure) { return try await hub.area() } catch { throw await ended(error) }
    }
    public func shareArea(_ sharing: AreaSharing, seq: Int, age: TimeInterval) async throws(HubFailure) -> AreaAnswer {
        do throws(HubFailure) { return try await hub.shareArea(sharing, seq: seq, age: age) } catch { throw await ended(error) }
    }
    /// A sign-in the hub ended takes the list with it, also with no screen up to sign out.
    private func ended(_ error: HubFailure) async -> HubFailure {
        if error == .signInNeeded || error == .accountInactive { await log.clear() }
        return error
    }
    public func reportArea(_ report: Presence.Report, seq: Int) async throws(HubFailure) -> AreaAnswer {
        let answer: AreaAnswer
        do throws(HubFailure) { answer = try await hub.reportArea(report, seq: seq) } catch {
            await log.replied(.failed, answer: error.word, to: report)
            throw await ended(error)
        }
        switch answer {
        case .taken: await log.sent(report)
        case .stopped: await log.replied(.refused, answer: "stopped", to: report)
        case .countUsed: await log.replied(.refused, answer: "count_used", to: report)
        case .refused: await log.replied(.refused, answer: "bad_request", to: report)
        }
        return answer
    }
    public func homeFirehouse() async throws(HubFailure) -> String? {
        do throws(HubFailure) { return try await hub.homeFirehouse() } catch { throw await ended(error) }
    }
}

private extension HubFailure {
    /// As a check says it.
    var word: String {
        switch self {
        case .unreachable: "offline"
        case .busy: "busy"
        case .signInNeeded: "unauthorized"
        case .accountInactive: "account_inactive"
        case .notAllowed: "forbidden"
        case .notServed: "not_found"
        default: "unexpected"
        }
    }
}
