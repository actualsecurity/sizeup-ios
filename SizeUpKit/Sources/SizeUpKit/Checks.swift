import Foundation
import Observation

/// One time the phone checked where it was for automatic duty. No coordinates.
public struct Check: Codable, Equatable, Sendable, Identifiable {
    /// What had the app running.
    public enum Cause: String, Codable, Sendable { case circle, moved, alert, refresh, opened }

    public enum Found: Codable, Equatable, Sendable {
        case inArea, outOfArea
        /// The firehouse's id.
        case at(String)

        init(_ report: Presence.Report) {
            if let house = report.at, !house.isEmpty { self = .at(house) } else { self = report.inside ? .inArea : .outOfArea }
        }

        /// Nil: what there is to say wasn't found just now.
        init?(fresh report: Presence.Report?) {
            guard let report, report.ageSeconds < 120 else { return nil }
            self.init(report)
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

    /// The same, from what there is to say now; an old finding is none.
    public func found(_ report: Presence.Report?, in id: Int?) { found(Check.Found(fresh: report), in: id) }

    /// The hub took this: said of the newest check, where it is the one that found it.
    public func sent(_ report: Presence.Report) {
        guard load(), let newest = items.first else { return }
        let found = Check.Found(report)
        guard newest.found == found || newest.found == nil && now().timeIntervalSince(newest.date) < 120 else { return }
        (items[0].found, items[0].isSent) = (found, true)
        save()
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

    public func person() async throws(HubFailure) -> String? { try await hub.person() }
    public func area() async throws(HubFailure) -> AreaState { try await hub.area() }
    public func shareArea(_ sharing: AreaSharing, seq: Int, age: TimeInterval) async throws(HubFailure) -> AreaAnswer {
        try await hub.shareArea(sharing, seq: seq, age: age)
    }
    public func reportArea(_ report: Presence.Report, seq: Int) async throws(HubFailure) -> AreaAnswer {
        let answer = try await hub.reportArea(report, seq: seq)
        if case .taken = answer { await log.sent(report) }
        return answer
    }
    public func homeFirehouse() async throws(HubFailure) -> String? { try await hub.homeFirehouse() }
}
