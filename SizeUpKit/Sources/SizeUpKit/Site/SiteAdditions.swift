import Foundation
import Observation

/// What waits on the phone to be sent, one folder each: it must outlive the app, and a photo is too big for the keychain.
///
/// Unreadable while the phone is locked, and never in a backup.
public struct SiteShelf: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    private var whoFile: URL { folder.appending(path: "who.json") }
    private func place(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory) }
    private func draftPlace(_ id: String) -> URL { folder.appending(path: "draft-\(id)", directoryHint: .isDirectory) }

    /// Who the hub last said is signed in on this phone, for where there is no signal to ask.
    struct Who: Codable {
        var device, person: String
        var offer: SiteOffer?
        /// Since when each person may no longer add.
        var lost: [String: Date] = [:]
        /// How many of each person's were removed after that, until they have been told.
        var removed: [String: Int]?
        /// When the hub was last heard to say that each still may not.
        var heard: [String: Date]?
        /// Under this sign-in the person chose to keep what others added.
        var keepsOthers: Bool?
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
        where !name.hasPrefix("new-") && !name.hasPrefix("draft-") && name != whoFile.lastPathComponent {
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

    func who() -> Who? {
        (try? Data(contentsOf: whoFile)).flatMap { try? JSONDecoder().decode(Who.self, from: $0) }
    }

    func keep(_ who: Who) {
        try? ready()
        try? write(JSONEncoder().encode(who), whoFile)
    }

    /// The draft as it is now; its picture only when that changes.
    func keep(_ draft: SiteDraft, file: Data? = nil) throws {
        try ready()
        let place = draftPlace(draft.id)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        if let file { try write(file, place.appending(path: "file")) }
        try write(JSONEncoder().encode(draft), place.appending(path: "draft.json"))
    }

    func drafts() -> [SiteDraft] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("draft-") }.sorted().compactMap {
            (try? Data(contentsOf: folder.appending(path: "\($0)/draft.json"))).flatMap { try? JSONDecoder().decode(SiteDraft.self, from: $0) }
        }
    }

    func draftFile(_ id: String) -> Data? { try? Data(contentsOf: draftPlace(id).appending(path: "file")) }
    func removeDraftFile(_ id: String) { try? FileManager.default.removeItem(at: draftPlace(id).appending(path: "file")) }
    func hasDraftFile(_ id: String) -> Bool { FileManager.default.fileExists(atPath: draftPlace(id).appending(path: "file").path) }
    func removeDraft(_ id: String) { try? FileManager.default.removeItem(at: draftPlace(id)) }

    private func ready() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func write(_ data: Data, _ file: URL) throws {
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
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
    /// Who is signed in; nil until the hub has said it for this sign-in.
    public private(set) var person: String?
    /// The hub has said that this person may no longer add: what they added is not sent, and goes after a week.
    public private(set) var isLost = false
    /// Drafts whose picture or PDF the phone wouldn't write: it is here only while the app is.
    public private(set) var notKept: Set<String> = []
    /// How many of theirs were removed after a week of that, and not yet acknowledged.
    public private(set) var removed = 0
    /// With nobody signed in, what is still on the phone, unsent: said so that it doesn't just vanish from sight.
    public private(set) var left = 0
    /// What this person has begun and not saved, one of each sort.
    public private(set) var drafts: [SiteDraft.Sort: SiteDraft] = [:]
    /// Added or begun on this phone by someone else, and never sent. Kept until that person, or whoever has the phone, says.
    public private(set) var others = 0
    /// Whether the person has still to be asked about those.
    public private(set) var asksAboutOthers = false

    /// How long what can no longer be sent is kept.
    nonisolated static let lostFor: TimeInterval = 7 * 86400

    public enum Stop: Sendable {
        case signIn, mayNotAdd
        /// The hub has adding switched off: nobody's permission taken away.
        case off
    }

    /// Sends of one that may fail before it is left to the person.
    nonisolated static let tries = 5
    /// How long to leave one after it failed this many times: 10 s, 30 s, 90 s, 270 s.
    nonisolated static func pause(_ misses: Int) -> Double { 10 * pow(3, Double(max(misses, 1) - 1)) }

    @ObservationIgnored public let hub: (any SiteHub)?
    @ObservationIgnored private let shelf: SiteShelf
    /// What the hub calls this sign-in; nil when nobody is signed in, or it can't be told yet.
    @ObservationIgnored private var device: String?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var draftFiles: [String: Data] = [:]
    @ObservationIgnored private let added = Bell()
    @ObservationIgnored private let asking = Bell()
    @ObservationIgnored private let pause: @Sendable (Int) -> Double
    /// How often each didn't get through in this run: those go after the others.
    @ObservationIgnored private(set) var misses: [String: Int] = [:]
    /// When those held, or waiting after a failure, may go again.
    @ObservationIgnored private(set) var holds: [String: ContinuousClock.Instant] = [:]

    public convenience init(hub: (any SiteHub)?, shelf: SiteShelf) { self.init(hub: hub, shelf: shelf, pause: Self.pause) }

    init(hub: (any SiteHub)?, shelf: SiteShelf, pause: @escaping @Sendable (Int) -> Double, now: @escaping @Sendable () -> Date = { .now }) {
        (self.hub, self.shelf, self.pause, self.now) = (hub, shelf, pause, now)
    }

    public var mayAdd: Bool { offer != nil }

    /// On this phone and nowhere else: what signing out deletes.
    public var unsent: Int { waiting.count + unreadable.count + drafts.values.count { $0.isBegun } }

    /// Signed in on this phone, as the hub calls the sign-in. Nothing is removed here: the same person has a new name for
    /// the phone after it was revoked, and who they are is for the hub to say.
    public func signedIn(as device: String) {
        self.device = device
        left = 0
        recall()
        added.ring()
    }

    private func recall() {
        if person == nil, hub != nil, let who = shelf.who(), who.device == device {
            (person, offer, isLost) = (who.person, who.offer, who.lost[who.person] != nil)
            removed = who.removed?[who.person] ?? 0
        }
        loadDrafts()
        read()
    }

    /// Asks what this person may add, about once a minute, so that a permission taken or given shows while the app is in
    /// front: soon again while there is no answer, and at once after a refusal. Until cancelled.
    public func follow() async { await follow(every: .seconds(60)) }

    func follow(every: Duration) async {
        var wait = Duration.seconds(2)
        while !Task.isCancelled {
            let heard = asking.rings
            let isAnswered = await look()
            guard !Task.isCancelled else { return }
            // (not every phone in the same second)
            _ = await asking.wait(since: heard, upTo: isAnswered ? every + every * Int.random(in: 0...10) / 60 : min(wait, every))
            wait = isAnswered ? .seconds(2) : min(wait * 2, .seconds(30))
        }
    }

    /// The hub refused something as not this person's to do.
    public func askAgain() { asking.ring() }

    /// Asks who this is and what they may add. Without an answer, what was said last stands: a basement has no signal.
    @discardableResult
    public func look() async -> Bool {
        guard let hub, let device else { return true }
        do throws(HubFailure) {
            let me = try await hub.me()
            guard self.device == device else { return true }
            adopt(me)
            if me.offer != nil, stopped != .signIn {
                if stopped == .off || stopped == .mayNotAdd { added.ring() }
                stopped = nil
            }
        } catch {
            guard self.device == device, [.notServed, .notAllowed].contains(error) else { return false }
            // (not offered at all, which takes nothing from anyone: what waits stays)
            offer = nil
            if error == .notServed { stopped = .off }
            if var who = shelf.who(), who.device == device {
                who.offer = nil
                shelf.keep(who)
            }
        }
        return true
    }

    private func adopt(_ me: SiteMe) {
        guard let device else { return }
        if person != me.person {
            (holds, misses, held, tried, gaveUp, drafts, draftFiles) = ([:], [:], [], [], [], [:], [:])
        }
        (person, offer) = (me.person, me.offer)
        var who = shelf.who() ?? .init(device: device, person: me.person)
        if who.device != device || who.person != me.person { who.keepsOthers = nil }
        (who.device, who.person, who.offer) = (device, me.person, me.offer)
        // (not heard of for a week: it may have been given back and taken again meanwhile, so the week starts over)
        let isStale = who.heard?[me.person].map { now().timeIntervalSince($0) > Self.lostFor } ?? false
        who.lost[me.person] = me.offer == nil ? (isStale ? nil : who.lost[me.person]) ?? now() : nil
        var heard = who.heard ?? [:]
        heard[me.person] = me.offer == nil ? now() : nil
        who.heard = heard
        isLost = who.lost[me.person] != nil
        // (only here, with the hub having just said they still may not: never on what was said before)
        if let since = who.lost[me.person], now().timeIntervalSince(since) > Self.lostFor {
            let count = remove(of: me.person)
            if count > 0 { who.removed = (who.removed ?? [:]).merging([me.person: count], uniquingKeysWith: +) }
        }
        removed = who.removed?[me.person] ?? 0
        shelf.keep(who)
        loadDrafts()
        read()
    }

    /// The person has been told what was removed.
    public func acknowledgeRemoved() {
        if let person, var who = shelf.who() {
            who.removed?[person] = nil
            shelf.keep(who)
        }
        removed = 0
    }

    /// How many there were that the person would have counted: those waiting, and those begun.
    @discardableResult
    private func remove(of owner: String) -> Int {
        var count = 0
        for item in (try? shelf.contents().items) ?? [] where item.owner == owner {
            shelf.remove(item.id)
            count += 1
        }
        for draft in shelf.drafts() where draft.owner == owner {
            shelf.removeDraft(draft.id)
            if draft.isBegun { count += 1 }
        }
        if person == owner { (drafts, draftFiles) = ([:], [:]) }
        return count
    }

    /// Those of this person that the phone has and this run doesn't know of.
    private func loadDrafts() {
        guard let person else { return }
        let saved = Set(((try? shelf.contents().items) ?? []).map(\.id))
        for var draft in shelf.drafts() where draft.owner == person {
            // (its picture is gone, or the app ended between taking it away and writing that down)
            if draft.hasFile, !shelf.hasDraftFile(draft.id) { draft.hasFile = false }
            // (saved, and the app ended before the draft was cleared)
            if saved.contains(draft.id) { shelf.removeDraft(draft.id) }
            else if drafts[draft.sort] == nil { drafts[draft.sort] = draft }
        }
    }

    // MARK: what is begun

    /// Takes the place of any other of its sort. The screens ask first where that one has something in it.
    public func begin(_ draft: SiteDraft) {
        guard let person else { return }
        var draft = draft
        draft.owner = person
        drop(draft.sort)
        drafts[draft.sort] = draft
        keep(draft)
    }

    public func edit(_ sort: SiteDraft.Sort, _ change: (inout SiteDraft) -> Void) {
        guard var draft = drafts[sort] else { return }
        change(&draft)
        guard draft != drafts[sort] else { return }
        drafts[sort] = draft
        // (a note's words all taken out again: the older ones must not come back)
        if sort == .note, !draft.isBegun { shelf.removeDraft(draft.id) }
        keep(draft)
    }

    /// The picture or PDF of the draft that asked for it. One that took so long that the draft has gone lands nowhere,
    /// never on another building's.
    @discardableResult
    public func attach(_ file: Data?, to id: String, _ change: (inout SiteDraft) -> Void = { _ in }) -> Bool {
        guard var draft = drafts.values.first(where: { $0.id == id }) else { return false }
        change(&draft)
        draft.hasFile = file != nil
        if file != nil { draft.hadFile = true }
        draftFiles[id] = file
        if file == nil { shelf.removeDraftFile(id) }
        drafts[draft.sort] = draft
        // (taken away is written too, though such a draft is no longer "begun")
        if file == nil { try? shelf.keep(draft) } else { keep(draft, file: file) }
        return true
    }

    public func file(of draft: SiteDraft) -> Data? {
        guard draft.hasFile else { return nil }
        if draftFiles[draft.id] == nil { draftFiles[draft.id] = shelf.draftFile(draft.id) }
        return draftFiles[draft.id]
    }

    public func drop(_ sort: SiteDraft.Sort) {
        guard let draft = drafts[sort] else { return }
        shelf.removeDraft(draft.id)
        drafts[sort] = nil
        draftFiles[draft.id] = nil
    }

    private func keep(_ draft: SiteDraft, file: Data? = nil) {
        // (one only opened isn't kept; if the phone won't take it now it is still here while the app is)
        guard draft.isBegun else { return }
        do {
            try shelf.keep(draft, file: file)
            if file != nil { notKept.remove(draft.id) }
        } catch {
            if file != nil { notKept.insert(draft.id) }
        }
    }

    /// Saved: from here on it is sent. The draft goes only once the item is on the phone.
    public func save(_ sort: SiteDraft.Sort) throws {
        guard let draft = drafts[sort], let offer else { throw HubFailure.notAllowed }
        let what: SiteItem.What
        switch sort {
        case .note:
            guard let kind = draft.noteKind ?? offer.notes.first else { throw HubFailure.notAllowed }
            guard draft.isBegun else { throw HubFailure.unexpected }
            what = .note(kind, draft.priority ?? .normal)
        case .point:
            guard let kind = draft.kind else { throw HubFailure.unexpected }
            what = .point(kind)
        case .photo: what = .photo(title: draft.title, heading: draft.heading)
        case .plan:
            guard let kind = draft.document ?? offer.plans.first else { throw HubFailure.notAllowed }
            what = .plan(kind, title: draft.title)
        }
        let hasFile = sort == .photo || sort == .plan, hasPin = sort == .point || sort == .photo
        let file = hasFile ? file(of: draft) : nil
        guard !hasFile || file != nil else { throw HubFailure.unexpected }
        try add(SiteItem(what, at: draft.place, spot: hasPin ? draft.spot : nil, floor: draft.floor,
                         note: sort == .plan ? "" : draft.note, id: draft.id, choice: draft.choice,
                         buildingName: draft.buildingName ?? ""), file: file)
        drop(sort)
    }

    /// The person chose another place on the map for one begun. What was typed and its file stay; the building is
    /// dropped, to be read again there (or before it is sent, where it can't be now).
    @discardableResult
    public func relocate(_ sort: SiteDraft.Sort, to point: Point, address: String = "") -> SitePlace? {
        guard let old = drafts[sort]?.place else { return nil }
        let new = old.moved(to: point, address: address)
        edit(sort) { ($0.place, $0.spot, $0.choice) = (new, point, nil) }
        return new
    }

    /// A new pick of the building at a place replaces the one of everything begun there.
    public func choose(_ choice: SiteChoice?, at place: SitePlace) {
        for sort in SiteDraft.Sort.allCases where drafts[sort]?.place == place { edit(sort) { $0.choice = choice } }
    }

    /// The person says which building one that waits belongs to, and it goes on.
    public func file(_ id: String, under choice: SiteChoice, named name: String = "") {
        guard var item = waiting.first(where: { $0.id == id }) else { return }
        item = SiteItem(item.what, at: item.place, spot: item.spot, floor: item.floor, note: item.note, id: item.id, added: item.added,
                        choice: choice, buildingName: name).owned(by: item.owner)
        settle(id)
        try? shelf.update(item)
        read()
        added.ring()
    }

    // MARK: what waits

    /// Kept before this returns: from then on closing the app loses nothing.
    public func add(_ item: SiteItem, file: Data? = nil) throws {
        guard let person else { throw HubFailure.signInNeeded }
        var item = item
        item.owner = person
        try shelf.put(item, file: file)
        read()
        added.ring()
    }

    public func file(_ id: String) -> Data? { if case .data(let data) = shelf.file(id) { data } else { nil } }

    /// Waiting for one place's page: added there, or within a few steps of it.
    public func waiting(at place: SitePlace) -> [SiteItem] {
        waiting.filter { item in
            if let call = place.call, item.place.call == call { return true }
            let north = abs(item.place.latitude - place.latitude), east = abs(item.place.longitude - place.longitude)
            // (a street's name alone is in more than one town, and runs a long way)
            if !place.address.isEmpty, item.place.address == place.address, north < 0.002, east < 0.0027 { return true }
            return north < 0.0005 && east < 0.0007
        }
    }

    /// The app is on screen again, or the signal may be back: try now.
    public func wake() {
        // (the phone may have been locked when this was first read)
        recall()
        added.ring()
    }

    /// The person moved the pin of one that waits, and it goes on.
    public func move(_ id: String, to spot: Point) {
        guard var item = waiting.first(where: { $0.id == id }) else { return }
        (item.spot, item.refusal) = (spot, nil)
        settle(id)
        try? shelf.update(item)
        read()
        added.ring()
    }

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

    /// The person signed out, having been asked: what is theirs goes. What others added stays for them.
    public func forget() {
        if let person { remove(of: person) }
        for id in unreadable { shelf.remove(id) }
        signedOut()
    }

    /// Leave them be: not asked again under this sign-in.
    public func keepOthers() {
        if var who = shelf.who() {
            who.keepsOthers = true
            shelf.keep(who)
        }
        asksAboutOthers = false
    }

    /// Whoever has the phone says what someone else added is not wanted.
    public func discardOthers() {
        guard let person else { return }
        for item in (try? shelf.contents().items) ?? [] where item.owner != person { shelf.remove(item.id) }
        for draft in shelf.drafts() where draft.owner != person { shelf.removeDraft(draft.id) }
        read()
    }

    /// Nobody is signed in: nothing is shown or sent, and what waits stays for the same person's return.
    public func signedOut() {
        left = ((try? shelf.contents().items.count) ?? 0) + shelf.drafts().count { $0.isBegun }
        (waiting, unreadable, fileGone, offer, device, person, isStuck, isLost, others, asksAboutOthers) = ([], [], [], nil, nil, nil, false, false, 0, false)
        (misses, holds, held, tried, gaveUp, stopped, drafts, draftFiles) = ([:], [:], [], [], [], nil, [:], [:])
        removed = 0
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

    /// Each that waits, once, one after another: notes and points first, so that a weak signal gets the shutoffs and elevators
    /// through. One that doesn't get through holds back none of the others. Whether one is still to be tried again.
    ///
    /// Before every send the hub is asked who this is: after an ended sign-in, or while the hub is being replaced, an
    /// upload can break off with no answer, which says nothing about why.
    @discardableResult
    func sendAll() async -> Bool {
        guard let hub, let device, let owner = person else { return false }
        read()
        var isStuck = false
        let inTurn = waiting.filter { !$0.isRefused && !gaveUp.contains($0.id) }.sorted {
            ($0.hasFile ? 1 : 0, misses[$0.id, default: 0], $0.added) < ($1.hasFile ? 1 : 0, misses[$1.id, default: 0], $1.added)
        }
        for item in inTurn {
            // (discarded, or signed out, while the one before was on its way)
            guard self.person == owner && self.device == device, waiting.contains(where: { $0.id == item.id }) else { continue }
            if let until = holds[item.id] {
                if .now < until {
                    if !held.contains(item.id) { isStuck = true }
                    continue
                }
                holds[item.id] = nil
                held.remove(item.id)
            }
            var file: Data?
            if item.hasFile {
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
                let me = try await hub.me()
                guard self.person == owner && self.device == device else { return false }
                adopt(me)
                // (someone else's sign-in by now: theirs is sent in its own round)
                guard me.person == owner else { return true }
                guard me.offer != nil else {
                    stopped = .mayNotAdd
                    return false
                }
                stopped = nil
            } catch {
                guard self.person == owner && self.device == device else { return false }
                if [.notServed, .notAllowed].contains(error) {
                    offer = nil
                    // (switched off is not this person's permission taken away, and isn't said to be)
                    stopped = error == .notAllowed ? .mayNotAdd : .off
                    return false
                }
                if error == .signInNeeded { stopped = .signIn }
                // (nothing was sent, so this counts against none of them)
                return true
            }
            do throws(HubFailure) {
                let answer = try await hub.send(item, file: file)
                guard self.person == owner && self.device == device else { return false }
                switch answer {
                case .taken:
                    shelf.remove(item.id)
                    settle(item.id)
                    sent += 1
                case .refused(let why):
                    if why == .notAllowed { askAgain() }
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
                guard self.person == owner && self.device == device else { return false }
                if [.signInNeeded, .accountInactive, .phoneLocked, .updateNeeded].contains(error) {
                    if error == .signInNeeded { stopped = .signIn }
                    return true
                }
                if error == .notAllowed { askAgain() }
                // (discarded while it was on its way)
                guard waiting.contains(where: { $0.id == item.id }) else { continue }
                misses[item.id, default: 0] += 1
                tried.insert(item.id)
                // (busy is no refusal: it goes on being tried, each time after longer)
                if misses[item.id, default: 0] >= Self.tries, error != .busy {
                    gaveUp.insert(item.id)
                    holds[item.id] = nil
                } else {
                    holds[item.id] = .now + .seconds(pause(min(misses[item.id, default: 0], Self.tries)))
                    isStuck = true
                }
            }
        }
        return isStuck
    }

    private func read() {
        guard let contents = try? shelf.contents() else { return }
        unreadable = contents.unreadable
        guard let person else { return (waiting, fileGone, others) = ([], [], 0) }
        waiting = contents.items.filter { $0.owner == person }
        others = contents.items.count - waiting.count + shelf.drafts().count { $0.owner != person && $0.isBegun }
        asksAboutOthers = others > 0 && shelf.who()?.keepsOthers != true
        fileGone = Set(waiting.filter { $0.hasFile && !shelf.hasFile($0.id) }.map(\.id))
    }
}

extension SiteItem {
    func owned(by owner: String) -> SiteItem {
        var item = self
        item.owner = owner
        return item
    }

    /// A photo or a plan goes with its file.
    var hasFile: Bool {
        switch what {
        case .photo, .plan: true
        case .point, .note: false
        }
    }
}
