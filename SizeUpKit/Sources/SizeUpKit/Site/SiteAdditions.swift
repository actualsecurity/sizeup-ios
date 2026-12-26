import Foundation
import Observation

/// What waits on the phone to be sent, one folder each: it must outlive the app, and a photo is too big for the keychain.
///
/// Unreadable while the phone hasn't been unlocked since it started, and never in a backup.
public struct SiteShelf: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    private var offerFile: URL { folder.appending(path: "offer.json") }
    private func place(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory) }

    private struct Offered: Codable {
        let owner: String, offer: SiteOffer
    }

    /// Whole or not at all: written aside, then moved into place.
    public func put(_ item: SiteItem, file: Data?) throws {
        try ready()
        let aside = folder.appending(path: "new-\(item.id)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: aside)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        if let file { try write(file, aside.appending(path: "file")) }
        try write(JSONEncoder().encode(item), aside.appending(path: "item.json"))
        try? FileManager.default.removeItem(at: place(item.id))
        try FileManager.default.moveItem(at: aside, to: place(item.id))
    }

    /// The same item, said differently: its file stays as it is.
    public func update(_ item: SiteItem) throws { try write(JSONEncoder().encode(item), place(item.id).appending(path: "item.json")) }

    /// The oldest first. Throws when the folder can't be read, which isn't the same as having nothing.
    public func items() throws -> [SiteItem] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix("new-") && $0 != offerFile.lastPathComponent }
            .compactMap { name in
                let file = place(name).appending(path: "item.json")
                guard FileManager.default.fileExists(atPath: file.path) else { return nil }
                return try JSONDecoder().decode(SiteItem.self, from: Data(contentsOf: file))
            }
            .sorted { ($0.added, $0.id) < ($1.added, $1.id) }
    }

    public func file(_ id: String) -> Data? { try? Data(contentsOf: place(id).appending(path: "file")) }

    public func remove(_ id: String) { try? FileManager.default.removeItem(at: place(id)) }

    /// Everything, the half-written too.
    public func empty() { try? FileManager.default.removeItem(at: folder) }

    /// What the hub last offered, for where there is no signal to ask.
    public func offer(for owner: String) -> SiteOffer? {
        guard let data = try? Data(contentsOf: offerFile), let kept = try? JSONDecoder().decode(Offered.self, from: data), kept.owner == owner else { return nil }
        return kept.offer
    }

    public func keep(_ offer: SiteOffer?, for owner: String) {
        guard let offer else { return _ = try? FileManager.default.removeItem(at: offerFile) }
        try? ready()
        try? write(JSONEncoder().encode(Offered(owner: owner, offer: offer)), offerFile)
    }

    private func ready() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func write(_ data: Data, _ file: URL) throws {
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}

/// What a person added on this phone and the hub doesn't have yet. Nothing is lost, and nothing goes twice.
@Observable @MainActor
public final class SiteAdditions {
    /// Not at the hub, the oldest first.
    public private(set) var waiting: [SiteItem] = []
    /// What may be added; nil when nothing may, and until that is known.
    public private(set) var offer: SiteOffer?
    /// Counts those the hub has taken: what is recorded at a place is worth reading again.
    public private(set) var sent = 0
    /// Tried, and the hub couldn't be reached.
    public private(set) var isStuck = false

    @ObservationIgnored public let hub: (any SiteHub)?
    @ObservationIgnored private let shelf: SiteShelf
    /// Who is signed in; nil when nobody is, or it can't be told yet.
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private let added = Bell()

    public init(hub: (any SiteHub)?, shelf: SiteShelf) { (self.hub, self.shelf) = (hub, shelf) }

    public var mayAdd: Bool { offer != nil }

    /// Signed in as this phone's `owner`. What someone else added here goes: it is not to be sent under this name.
    public func signedIn(as owner: String) {
        self.owner = owner
        for item in (try? shelf.items()) ?? [] where item.owner != owner { shelf.remove(item.id) }
        offer = hub == nil ? nil : shelf.offer(for: owner)
        read()
        added.ring()
    }

    /// Asks what may be added. Without an answer, what was said last stands: a basement has no signal.
    public func look() async {
        guard let hub, let owner else { return }
        do throws(HubFailure) {
            let now = try await hub.offer()
            guard self.owner == owner else { return }
            offer = now
            shelf.keep(now, for: owner)
        } catch {
            guard self.owner == owner, [.notServed, .notAllowed].contains(error) else { return }
            offer = nil
            shelf.keep(nil, for: owner)
        }
    }

    /// Kept before this returns: from then on closing the app loses nothing.
    public func add(_ item: SiteItem, file: Data? = nil) throws {
        guard let owner else { throw HubFailure.signInNeeded }
        var item = item
        item.owner = owner
        try shelf.put(item, file: file)
        read()
        added.ring()
    }

    public func file(_ id: String) -> Data? { shelf.file(id) }

    /// Waiting for one place's page: added there, or within a few steps of it.
    public func waiting(at place: SitePlace) -> [SiteItem] {
        waiting.filter { item in
            if let call = place.call, item.place.call == call { return true }
            if !place.address.isEmpty, item.place.address == place.address { return true }
            return abs(item.place.latitude - place.latitude) < 0.0005 && abs(item.place.longitude - place.longitude) < 0.0007
        }
    }

    /// The person wants a refused one tried once more.
    public func retry(_ id: String) {
        guard var item = waiting.first(where: { $0.id == id }) else { return }
        item.isRefused = false
        try? shelf.update(item)
        read()
        added.ring()
    }

    /// The person's own word, never the app's.
    public func discard(_ id: String) {
        shelf.remove(id)
        read()
    }

    /// Signed out: all of it goes. Asked first where the person can be asked.
    public func forget() {
        shelf.empty()
        (waiting, offer, owner, isStuck) = ([], nil, nil, false)
    }

    /// Nobody is signed in: nothing is shown or sent, and what waits stays for the same person's return.
    public func signedOut() { (waiting, offer, owner, isStuck) = ([], nil, nil, false) }

    /// Sends what waits until the hub has it. Runs while the app does.
    public func deliver() async {
        var failures = 0
        while !Task.isCancelled {
            let heard = added.rings
            let failed = await sendAll()
            guard !Task.isCancelled else { return }
            failures = failed ? failures + 1 : 0
            isStuck = failed
            // (after a deploy every phone tries again: not all in the same second)
            _ = await added.wait(since: heard, upTo: failed ? .seconds(Double(min(3 * failures, 30)) + .random(in: 0...1)) : .seconds(3600))
        }
    }

    /// Each that waits, once. Whether one couldn't be got to the hub.
    @discardableResult
    func sendAll() async -> Bool {
        guard let hub, let owner else { return false }
        read()
        for item in waiting where !item.isRefused {
            // (discarded, or signed out, while the one before was on its way)
            guard self.owner == owner, waiting.contains(where: { $0.id == item.id }) else { continue }
            let file = shelf.file(item.id)
            // (kept, but unreadable just now: a locked phone. Never sent without its picture.)
            if file == nil, !item.isPoint { return true }
            do throws(HubFailure) {
                let answer = try await hub.send(item, file: file)
                guard self.owner == owner else { return false }
                switch answer {
                case .taken:
                    shelf.remove(item.id)
                    sent += 1
                case .refused:
                    var refused = item
                    refused.isRefused = true
                    try? shelf.update(refused)
                }
                read()
            } catch {
                return true
            }
        }
        return false
    }

    private func read() {
        guard let owner, let items = try? shelf.items() else { return }
        waiting = items.filter { $0.owner == owner }
    }
}

extension SiteItem {
    var isPoint: Bool { if case .point = what { true } else { false } }
}
