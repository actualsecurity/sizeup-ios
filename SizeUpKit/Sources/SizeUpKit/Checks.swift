import Foundation
import Observation

/// One time the phone checked where it was for automatic duty. No coordinates.
public struct Check: Codable, Equatable, Sendable, Identifiable {
    /// What had the app running.
    /// `circle`: an event of one. `record`: iOS's record of one, read where no event came.
    public enum Cause: String, Codable, Sendable { case circle, record, moved, alert, refresh, opened }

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
}

/// The last checks, newest first, on this phone only: to see on a real one what woke the app and what came of it.
@Observable @MainActor
public final class CheckLog {
    public static let kept = 30
    public private(set) var items: [Check] = []
    @ObservationIgnored private let file: KeptFile<[Check]>
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private let now: () -> Date
    /// Told of each report the hub takes.
    @ObservationIgnored var taken: @MainActor (Presence.Report) -> Void = { _ in }
    /// The row of the wake under way: what is read of the records meanwhile is part of it.
    @ObservationIgnored private var open: Int?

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
            if !items[index].isSent { items[index].found = found }
            save()
            return open
        }
        // A record and the wake or event that goes with it, moments apart, are one row.
        if let newest = items.first, newest.found == found, now().timeIntervalSince(newest.date) < 10 {
            if cause == .record && (newest.cause == .circle || newest.cause == .moved) { return newest.id }
            if newest.cause == .record && (cause == .circle || cause == .moved) {
                rename(cause)
                return newest.id
            }
        }
        let id = (items.first?.id ?? 0) + 1
        items = Array(([Check(id: id, date: now(), cause: cause, found: found)] + items).prefix(Self.kept))
        save()
        return id
    }

    /// What a check under way came to, when it is known only at its end.
    public func found(_ found: Check.Found?, in id: Int?) {
        guard let found, let index = items.firstIndex(where: { $0.id == id }), !items[index].isSent else { return }
        items[index].found = found
        save()
    }

    /// An event came for what was read from the record.
    func wasEvent() {
        if load(), items.first?.cause == .record { rename(.circle) }
    }

    private func rename(_ cause: Check.Cause) {
        let old = items[0]
        items[0] = Check(id: old.id, date: old.date, cause: cause, found: old.found, isSent: old.isSent)
        save()
    }

    /// The hub took this: said of the newest check, where it is the one that found it.
    public func sent(_ report: Presence.Report) {
        taken(report)
        guard load(), let newest = items.first else { return }
        let found = Check.Found(report)
        guard newest.found == found || newest.found == nil && now().timeIntervalSince(newest.date) < 120 else { return }
        (items[0].found, items[0].isSent) = (found, true)
        save()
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

    /// Signed out.
    public func clear() {
        items = []
        isLoaded = true
        file.remove()
    }

    private func save() { try? file.write(items) }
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
        do throws(HubFailure) { answer = try await hub.reportArea(report, seq: seq) } catch { throw await ended(error) }
        if case .taken = answer { await log.sent(report) }
        return answer
    }
    public func homeFirehouse() async throws(HubFailure) -> String? {
        do throws(HubFailure) { return try await hub.homeFirehouse() } catch { throw await ended(error) }
    }
}
