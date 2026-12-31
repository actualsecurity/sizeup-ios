import Foundation
import Observation

/// The rigs this person wants shown first, and the ones they have been offered, for Settings to list. Kept on the phone
/// until they sign out. The hub never hears of it.
@MainActor @Observable
public final class RigStars {
    public struct Kept: Codable, Equatable, Sendable {
        /// The person, as others see them; nil until the hub has said who.
        var person: String?
        /// Board codes. Nil: nothing chosen, so their primary unit is shown first.
        var stars: Set<String>?
        /// Board codes of those offered to them.
        var offered: Set<String> = []
        /// An admin listed the rigs they drive.
        var isOwnList = false
        /// An open call asked them which rig, or didn't; nil until one has been read.
        var isAsked: Bool?

        public init() {}
    }

    private var kept = Kept()
    /// Nil for a local hub's made-up device: nothing outlives a run there.
    @ObservationIgnored private let file: KeptFile<Kept>?
    @ObservationIgnored private var isLoaded = false

    public init(file: KeptFile<Kept>?) {
        self.file = file
        load()
    }

    public var stars: Set<String>? { kept.stars }
    public var offered: Set<String> { kept.offered }
    public var isOwnList: Bool { kept.isOwnList }
    public var isAsked: Bool? { kept.isAsked }

    /// Before the phone's first unlock the file can't be read, which is not "nothing kept": tried again before any change.
    private func load() {
        guard !isLoaded else { return }
        guard let file else { return isLoaded = true }
        do {
            let read = try file.read()
            if let read { kept = read }
            isLoaded = true
        } catch {}
    }

    private func change(_ one: (inout Kept) -> Void) {
        load()
        var new = kept
        one(&new)
        guard new != kept else { return }
        kept = new
        guard isLoaded, let file else { return }
        try? FileManager.default.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? file.write(new)
    }

    /// Who is signed in, once the hub has said: another person's choice never stands.
    public func signedIn(as person: String) {
        change { kept in
            if let before = kept.person, before != person { kept = Kept() }
            kept.person = person
        }
    }

    /// The star of one rig, on or off. `primary`: theirs, which has one while they have chosen nothing.
    public func star(_ code: String, _ isOn: Bool, primary: String?) {
        change { kept in
            var stars = kept.stars ?? Set([primary].compactMap(\.self).filter { !$0.isEmpty })
            if isOn { stars.insert(code) } else { stars.remove(code) }
            kept.stars = stars
        }
    }

    /// Back to their primary unit.
    public func reset() { change { $0.stars = nil } }

    /// What an open call offered them. One no longer offered stays listed unless the board has it free: then it is no
    /// longer theirs to drive. With no board read, all stay.
    public func saw(_ list: Coming, board: [Rig]) {
        guard list.isOpen else { return }
        change { kept in
            guard let choice = list.rigChoice else { return kept.isAsked = false }
            let now = Set((choice.rigs + choice.others + (choice.sceneRigs ?? []) + choice.sceneOthers).map(\.name))
            let states = Dictionary(board.filter(\.isOurs).map { ($0.name, $0.state) }) { one, _ in one }
            kept.offered = now.union(kept.offered.filter { states.isEmpty || states[$0].map { $0 != .available } == true })
            (kept.isAsked, kept.isOwnList) = (true, choice.isOwnList)
        }
    }

    /// The rigs Settings lists, by board code: their primary first, then the board's order. With no driver list they may
    /// pick any of the department's (never a chief's car). Starred ones stay listed even when not on offer.
    public func listed(primary: String?, board: [Rig]) -> [String] {
        let ours = board.filter { $0.isOurs && $0.kind != "chief" }.map(\.name)
        var codes = kept.offered.union(kept.stars ?? [])
        if kept.isAsked == true, !kept.isOwnList { codes.formUnion(ours) }
        if let primary, !primary.isEmpty { codes.insert(primary) }
        let order = Dictionary(ours.enumerated().map { ($1, $0) }) { one, _ in one }
        return codes.sorted { a, b in
            (a == primary ? 0 : 1, order[a] ?? Int.max, a) < (b == primary ? 0 : 1, order[b] ?? Int.max, b)
        }
    }

    /// Signed out.
    public func forget() {
        (kept, isLoaded) = (Kept(), true)
        file?.remove()
    }
}
