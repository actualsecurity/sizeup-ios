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

    public struct Contents: Sendable {
        /// The oldest first.
        public var items: [SiteItem] = []
        /// Kept, and this version can't make sense of them: damaged, or written by a later one.
        public var unreadable: [String] = []
    }

    public enum File: Equatable, Sendable {
        case data(Data)
        /// Gone for good.
        case gone
        /// There, and can't be read now: the phone is locked.
        case locked
    }

    /// Throws when the phone won't let it be read, which isn't the same as having nothing. One that can't be made sense of
    /// holds back none of the others.
    public func contents() throws -> Contents {
        var contents = Contents()
        guard FileManager.default.fileExists(atPath: folder.path) else { return contents }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        where !name.hasPrefix("new-") && name != offerFile.lastPathComponent {
            do {
                let data = try Data(contentsOf: place(name).appending(path: "item.json"))
                let item = try JSONDecoder().decode(SiteItem.self, from: data)
                guard item.id == name else { throw CocoaError(.fileReadCorruptFile) }
                contents.items.append(item)
            } catch let error as CocoaError where error.code == .fileReadNoPermission {
                throw error
            } catch {
                contents.unreadable.append(name)
            }
        }
        contents.items.sort { ($0.added, $0.id) < ($1.added, $1.id) }
        return contents
    }

    public func file(_ id: String) -> File {
        do { return .data(try Data(contentsOf: place(id).appending(path: "file"))) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .gone }
        catch { return .locked }
    }

    public func hasFile(_ id: String) -> Bool { FileManager.default.fileExists(atPath: place(id).appending(path: "file").path) }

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
    /// Kept, and can't be read: shown so that the person knows, until they discard it.
    public private(set) var unreadable: [String] = []
    /// Those waiting whose picture or PDF is gone: they can't be sent any more.
    public private(set) var fileGone: Set<String> = []
    /// Those the hub has asked to have later: too many for now.
    public private(set) var held: Set<String> = []
    /// What may be added; nil when nothing may, and until that is known.
    public private(set) var offer: SiteOffer?
    /// Counts those the hub has taken: what is recorded at a place is worth reading again.
    public private(set) var sent = 0
    /// Tried, and the hub couldn't be reached.
    public private(set) var isStuck = false
    /// Those whose sending has failed at least once since the app started or the person last said to try.
    public private(set) var tried: Set<String> = []
    /// Those that failed so often that they are left until the person says. Nothing of them is lost.
    public private(set) var gaveUp: Set<String> = []
    /// Why nothing at all is being sent.
    public private(set) var stopped: Stop?

    public enum Stop: Sendable { case signIn, mayNotAdd }

    /// Sends of one that may fail before it is left to the person.
    nonisolated static let tries = 5
    /// How long to leave one after it failed this many times: 10 s, 30 s, 90 s, 270 s.
    nonisolated static func pause(_ misses: Int) -> Double { 10 * pow(3, Double(max(misses, 1) - 1)) }

    @ObservationIgnored public let hub: (any SiteHub)?
    @ObservationIgnored private let shelf: SiteShelf
    /// Who is signed in; nil when nobody is, or it can't be told yet.
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private let added = Bell()
    @ObservationIgnored private let pause: @Sendable (Int) -> Double
    /// How often each didn't get through in this run: those go after the others.
    @ObservationIgnored private(set) var misses: [String: Int] = [:]
    /// When those held, or waiting after a failure, may go again.
    @ObservationIgnored private(set) var holds: [String: ContinuousClock.Instant] = [:]

    public convenience init(hub: (any SiteHub)?, shelf: SiteShelf) { self.init(hub: hub, shelf: shelf, pause: Self.pause) }

    init(hub: (any SiteHub)?, shelf: SiteShelf, pause: @escaping @Sendable (Int) -> Double) {
        (self.hub, self.shelf, self.pause) = (hub, shelf, pause)
    }

    public var mayAdd: Bool { offer != nil }

    /// Signed in as this phone's `owner`. What someone else added here goes: it is not to be sent under this name.
    public func signedIn(as owner: String) {
        self.owner = owner
        for item in (try? shelf.contents().items) ?? [] where item.owner != owner { shelf.remove(item.id) }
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

    public func file(_ id: String) -> Data? { if case .data(let data) = shelf.file(id) { data } else { nil } }

    /// Waiting for one place's page: added there, or within a few steps of it.
    public func waiting(at place: SitePlace) -> [SiteItem] {
        waiting.filter { item in
            if let call = place.call, item.place.call == call { return true }
            if !place.address.isEmpty, item.place.address == place.address { return true }
            return abs(item.place.latitude - place.latitude) < 0.0005 && abs(item.place.longitude - place.longitude) < 0.0007
        }
    }

    /// The app is on screen again, or the signal may be back: try now.
    public func wake() { added.ring() }

    /// The person wants a refused one, or one that was left, tried once more.
    public func retry(_ id: String) {
        guard var item = waiting.first(where: { $0.id == id }) else { return }
        item.refusal = nil
        settle(id)
        try? shelf.update(item)
        read()
        added.ring()
    }

    /// The person's own word, never the app's.
    public func discard(_ id: String) {
        shelf.remove(id)
        settle(id)
        read()
    }

    /// Nothing more is remembered of one that is gone or stopped: a hold left behind would wake `deliver` for ever.
    private func settle(_ id: String) {
        holds[id] = nil
        misses[id] = nil
        held.remove(id)
        tried.remove(id)
        gaveUp.remove(id)
    }

    /// Signed out: all of it goes. Asked first where the person can be asked.
    public func forget() {
        shelf.empty()
        signedOut()
    }

    /// Nobody is signed in: nothing is shown or sent, and what waits stays for the same person's return.
    public func signedOut() {
        (waiting, unreadable, fileGone, offer, owner, isStuck) = ([], [], [], nil, nil, false)
        (misses, holds, held, tried, gaveUp, stopped) = ([:], [:], [], [], [], nil)
    }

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
            var wait = failed ? Duration.seconds(Double(min(3 * failures, 30)) + .random(in: 0...1)) : .seconds(3600)
            if let next = holds.values.min() { wait = min(wait, max(.seconds(1), next - .now)) }
            _ = await added.wait(since: heard, upTo: wait)
        }
    }

    /// Each that waits, once, one after another: points first, so that a weak signal gets the shutoffs and elevators
    /// through. One that doesn't get through holds back none of the others. Whether one is still to be tried again.
    ///
    /// Before every send the hub is asked who this is: after an ended sign-in, or while the hub is being replaced, an
    /// upload can break off with no answer, which says nothing about why.
    @discardableResult
    func sendAll() async -> Bool {
        guard let hub, let owner else { return false }
        read()
        var isStuck = false
        let inTurn = waiting.filter { !$0.isRefused && !gaveUp.contains($0.id) }.sorted {
            ($0.isPoint ? 0 : 1, misses[$0.id, default: 0], $0.added) < ($1.isPoint ? 0 : 1, misses[$1.id, default: 0], $1.added)
        }
        for item in inTurn {
            // (discarded, or signed out, while the one before was on its way)
            guard self.owner == owner, waiting.contains(where: { $0.id == item.id }) else { continue }
            if let until = holds[item.id] {
                if .now < until {
                    if !held.contains(item.id) { isStuck = true }
                    continue
                }
                holds[item.id] = nil
                held.remove(item.id)
            }
            var file: Data?
            if !item.isPoint {
                // (never sent without its picture)
                switch shelf.file(item.id) {
                case .data(let data): file = data
                case .gone: continue
                case .locked:
                    isStuck = true
                    continue
                }
            }
            do throws(HubFailure) {
                let now = try await hub.offer()
                guard self.owner == owner else { return false }
                offer = now
                shelf.keep(now, for: owner)
                guard now != nil else {
                    stopped = .mayNotAdd
                    return false
                }
                stopped = nil
            } catch {
                guard self.owner == owner else { return false }
                if [.notServed, .notAllowed].contains(error) {
                    (offer, stopped) = (nil, .mayNotAdd)
                    shelf.keep(nil, for: owner)
                    return false
                }
                if error == .signInNeeded { stopped = .signIn }
                // (nothing was sent, so this counts against none of them)
                return true
            }
            do throws(HubFailure) {
                let answer = try await hub.send(item, file: file)
                guard self.owner == owner else { return false }
                switch answer {
                case .taken:
                    shelf.remove(item.id)
                    settle(item.id)
                    sent += 1
                case .refused(let why):
                    var refused = item
                    refused.refusal = why
                    try? shelf.update(refused)
                    settle(item.id)
                case .later(let seconds):
                    holds[item.id] = .now + .seconds(seconds)
                    held.insert(item.id)
                }
                read()
            } catch {
                guard self.owner == owner else { return false }
                if [.signInNeeded, .accountInactive, .phoneLocked, .updateNeeded].contains(error) {
                    if error == .signInNeeded { stopped = .signIn }
                    return true
                }
                // (discarded while it was on its way)
                guard waiting.contains(where: { $0.id == item.id }) else { continue }
                misses[item.id, default: 0] += 1
                tried.insert(item.id)
                if misses[item.id, default: 0] >= Self.tries {
                    gaveUp.insert(item.id)
                    holds[item.id] = nil
                } else {
                    holds[item.id] = .now + .seconds(pause(misses[item.id, default: 0]))
                    isStuck = true
                }
            }
        }
        return isStuck
    }

    private func read() {
        guard let owner, let contents = try? shelf.contents() else { return }
        waiting = contents.items.filter { $0.owner == owner }
        unreadable = contents.unreadable
        fileGone = Set(waiting.filter { !$0.isPoint && !shelf.hasFile($0.id) }.map(\.id))
    }
}

extension SiteItem {
    var isPoint: Bool { if case .point = what { true } else { false } }
}
