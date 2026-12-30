import Foundation
import Observation

/// Who is in the area, for the Duty screen: read while it is up, and again when the hub says it changed.
@Observable @MainActor
public final class InArea {
    private var people: [AreaState.Person]?
    /// Since when what is listed couldn't be read again; nil while it can.
    public private(set) var oldSince: Date?

    @ObservationIgnored private let hub: (any AreaHub)?
    @ObservationIgnored private let bell = Bell()
    @ObservationIgnored private var readAt: Date?
    /// Counts the sign-outs: what was asked for before one isn't taken after it.
    @ObservationIgnored private var forgets = 0

    public init(hub: (any AreaHub)?) { self.hub = hub }

    /// Not those the list above has, and not a row that has run out. Nil where the hub keeps no such list, and until
    /// it has been read.
    public func members(except onDuty: Set<Member.ID>, at now: Date) -> [Member]? {
        people.map { $0.filter { !onDuty.contains($0.id) && ($0.expires.map { $0 > now } ?? true) }.map(\.member) }
    }

    /// When that person's phone was last heard.
    public func heard(_ id: Member.ID) -> Date? { people?.first { $0.id == id }?.heard }

    public func hear() { bell.ring() }

    public func forget() {
        forgets += 1
        (people, oldSince, readAt) = (nil, nil, nil)
    }

    func read() async {
        guard let hub else { return }
        let before = forgets
        do throws(HubFailure) {
            let area = try await hub.area()
            guard !Task.isCancelled, before == forgets else { return }
            (people, oldSince, readAt) = (area.people, nil, .now)
        } catch {
            guard !Task.isCancelled, before == forgets else { return }
            if error == .notServed { (people, oldSince, readAt) = (nil, nil, nil) } else { oldSince = readAt }
        }
    }

    /// Reads until cancelled.
    public func follow() async {
        while !Task.isCancelled {
            let heard = bell.rings
            await read()
            // (every phone hears of a change at the same moment)
            if await bell.wait(since: heard, upTo: .seconds(30)) != .nothing { try? await Task.sleep(for: .milliseconds(.random(in: 0...800))) }
        }
    }
}
