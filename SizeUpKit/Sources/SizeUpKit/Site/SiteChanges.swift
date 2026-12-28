import Foundation
import Observation

// Changing and removing what is recorded. Nothing here is kept to send later: a change made against what was read an
// hour ago could undo somebody's newer work. Who may is the hub's to say (`canChange`, and its answer).

/// One recorded thing, as the hub names it.
public struct SiteTarget: Hashable, Sendable {
    /// Photos and plans are both documents there. A note is an address note.
    public enum Sort: Hashable, Sendable { case point, document, note }
    public let sort: Sort
    public let id: String
    public init(_ sort: Sort, _ id: String) { (self.sort, self.id) = (sort, id) }
}

/// What of it a person can change. A point has a kind and no title or direction; a document the other way round; an
/// address note has a category, a priority and its words (`note`).
public struct SiteFields: Equatable, Sendable {
    public var kind: SitePointKind?
    public var title, floor, note: String
    public var point: Point?
    /// Degrees from true north; nil: no direction.
    public var heading: Double?
    public var category: SiteNoteKind?
    public var priority: SiteNotePriority?

    public init(kind: SitePointKind? = nil, title: String = "", floor: String = "", note: String = "", point: Point? = nil, heading: Double? = nil,
                category: SiteNoteKind? = nil, priority: SiteNotePriority? = nil) {
        (self.kind, self.title, self.floor, self.note, self.point, self.heading) = (kind, title, floor, note, point, heading)
        (self.category, self.priority) = (category, priority)
    }
}

/// One recorded thing as it was read.
public struct SiteRecorded: Equatable, Sendable {
    public let target: SiteTarget
    public let version: Int
    public let canChange: Bool
    public let fields: SiteFields
    /// A document's kind, for people: "Photo", "Floor plan".
    public let kindName: String
    /// Matched by place, not by the building: it may be the neighbour's.
    public let isNearby: Bool
    /// Filed under another address in the same building.
    public let atAddress: String?

    public init(target: SiteTarget, version: Int, canChange: Bool, fields: SiteFields, kindName: String = "", isNearby: Bool = false, atAddress: String? = nil) {
        (self.target, self.version, self.canChange, self.fields, self.kindName, self.isNearby) = (target, version, canChange, fields, kindName, isNearby)
        self.atAddress = atAddress
    }

    /// "Gas shutoff", "Photo: Rear door".
    public var name: String {
        if let kind = fields.kind { return kind.name }
        if let category = fields.category { return "\(category.name) note" }
        return fields.title.isEmpty || fields.title == kindName ? kindName : "\(kindName): \(fields.title)"
    }

    /// The name with what tells two alike apart: "Knox box, floor 2, may be next door".
    public var fullName: String {
        [name, fields.floor.isEmpty ? "" : "floor \(fields.floor)", atAddress.map { "at \($0)" } ?? (isNearby ? "may be next door" : "")].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension SiteRecord {
    public func item(_ target: SiteTarget) -> SiteRecorded? {
        switch target.sort {
        case .note: notes.first { $0.id == target.id }.map(\.recorded)
        case .point: points.first { $0.id == target.id }.map(\.recorded)
        case .document: photos.first { $0.id == target.id }.map(\.recorded) ?? plans.first { $0.id == target.id }.map(\.recorded)
        }
    }
}

extension SiteRecord.Note {
    public var recorded: SiteRecorded {
        SiteRecorded(target: SiteTarget(.note, id), version: version, canChange: canChange,
                     fields: SiteFields(note: text, category: category, priority: priority), isNearby: isNearby, atAddress: atAddress)
    }
}

extension SiteRecord.SitePoint {
    public var recorded: SiteRecorded {
        SiteRecorded(target: SiteTarget(.point, id), version: version, canChange: canChange,
                     fields: SiteFields(kind: kind, floor: floor, note: note, point: point), isNearby: isNearby, atAddress: atAddress)
    }
}

extension SiteRecord.Photo {
    public var recorded: SiteRecorded {
        SiteRecorded(target: SiteTarget(.document, id), version: version, canChange: canChange,
                     fields: SiteFields(title: title, floor: floor, note: note, point: point, heading: heading), kindName: SiteDocumentKind.photo.name, isNearby: isNearby, atAddress: atAddress)
    }
}

extension SiteRecord.Plan {
    public var recorded: SiteRecorded {
        SiteRecorded(target: SiteTarget(.document, id), version: version, canChange: canChange,
                     fields: SiteFields(title: title, floor: floor, note: note, point: point, heading: heading), kindName: kindName, isNearby: isNearby, atAddress: atAddress)
    }
}

/// What is sent: the version the person was looking at, and only what they changed.
public struct SiteChange: Equatable, Sendable {
    public var version: Int
    public var kind: SitePointKind?
    /// Empty `floor`: none.
    public var title, floor, note: String?
    public var point: Point?
    /// `.some(nil)`: no direction.
    public var heading: Double??
    public var category: SiteNoteKind?
    public var priority: SiteNotePriority?

    public init(version: Int, kind: SitePointKind? = nil, title: String? = nil, floor: String? = nil, note: String? = nil,
                point: Point? = nil, heading: Double?? = nil, category: SiteNoteKind? = nil, priority: SiteNotePriority? = nil) {
        (self.version, self.kind, self.title, self.floor, self.note, self.point, self.heading) = (version, kind, title, floor, note, point, heading)
        (self.category, self.priority) = (category, priority)
    }

    public var isEmpty: Bool { self == SiteChange(version: version) }

    /// From what was read (`item`) to what the person has (`fields`).
    public init(_ fields: SiteFields, of item: SiteRecorded) {
        let was = item.fields
        func words(_ now: String, _ before: String, _ length: Int) -> String? {
            let now = String(now.trimmingCharacters(in: .whitespacesAndNewlines).prefix(length))
            return now == before ? nil : now
        }
        self.init(version: item.version)
        if fields.kind != was.kind { kind = fields.kind }
        if item.target.sort == .document, fields.title != was.title {
            // (the hub wants a title on every document: the kind's name where the person left none)
            let own = words(fields.title, "", SiteLimit.title) ?? item.kindName
            if own != was.title { title = own }
        }
        if fields.floor != was.floor { floor = words(fields.floor, was.floor, SiteLimit.floor) }
        if fields.note != was.note { note = words(fields.note, was.note, item.target.sort == .note ? SiteLimit.addressNote : SiteLimit.note) }
        if fields.category != was.category { category = fields.category }
        if fields.priority != was.priority { priority = fields.priority }
        if fields.point != was.point { point = fields.point }
        if item.target.sort == .document, fields.heading != was.heading { heading = .some(fields.heading) }
    }
}

public enum SiteChangeAnswer: Sendable, Equatable {
    case saved
    /// Gone, or no longer this person's to see.
    case removed
    /// Somebody else changed it since that version. Nothing was changed.
    case conflict
    case refused(SiteRefusal)
}

/// What a person is changing or removing, and what came of asking. Kept while the app runs, so that leaving for a call
/// loses nothing typed; a new sign-in starts empty.
@Observable @MainActor
public final class SiteChanges {
    public enum Problem: Equatable, Sendable {
        /// No way to the hub at all: nothing was changed.
        case noSignal
        /// Asked, and no answer came: it may or may not have been done. Asking again is safe.
        case noAnswer
        /// It changed since it was read, and what it says now couldn't be read.
        case conflictUnread
        case refused(SiteRefusal)
        case failed(HubFailure)
    }

    public struct Edit: Equatable, Sendable {
        /// As last read.
        public fileprivate(set) var item: SiteRecorded
        public let place: SitePlace
        public fileprivate(set) var mine: SiteFields
        /// Somebody else changed it: what it said before that, so that the difference can be said.
        public fileprivate(set) var before: SiteFields?
        public fileprivate(set) var isSending = false
        public fileprivate(set) var problem: Problem?

        public var change: SiteChange { SiteChange(mine, of: item) }
        public var isChanged: Bool { !change.isEmpty }
    }

    public struct Removal: Equatable, Sendable {
        public fileprivate(set) var item: SiteRecorded
        /// Somebody else changed it: `item` is what it says now, and the person decides.
        public fileprivate(set) var isConflict = false
        public fileprivate(set) var isSending = false
        public fileprivate(set) var problem: Problem?
    }

    public private(set) var edits: [SiteTarget: Edit] = [:]
    public private(set) var removals: [SiteTarget: Removal] = [:]
    /// Found gone, and not yet read again.
    public private(set) var gone: Set<SiteTarget> = []
    /// The name of one that was found gone, until the person has seen it said.
    public private(set) var goneName: String?
    /// Counts what was saved, removed or found changed: the place is worth reading again.
    public private(set) var done = 0
    @ObservationIgnored private var sign = 0

    public init() {}

    /// Another person, or none.
    public func reset() { (edits, removals, gone, goneName, sign) = ([:], [:], [], nil, sign + 1) }

    public func acknowledgeGone() { goneName = nil }

    /// A save or a removal of it is on its way: nothing of it is changed or left until that is answered.
    public func isSending(_ target: SiteTarget) -> Bool { edits[target]?.isSending == true || removals[target]?.isSending == true }

    /// Goes on with what the person had typed, or starts from what was read.
    public func begin(_ item: SiteRecorded, at place: SitePlace) {
        guard !isSending(item.target) else { return }
        removals[item.target] = nil
        if edits[item.target]?.isChanged == true { return catchUp(item) }
        edits[item.target] = Edit(item: item, place: place, mine: item.fields)
    }

    public func edit(_ target: SiteTarget, _ change: (inout SiteFields) -> Void) {
        guard var edit = edits[target], !isSending(target) else { return }
        change(&edit.mine)
        guard edit.mine != edits[target]?.mine else { return }
        edits[target] = edit
    }

    /// The person leaves it as it is at the hub.
    public func drop(_ target: SiteTarget) { if !isSending(target) { edits[target] = nil } }

    public func keep(_ target: SiteTarget) { if !isSending(target) { removals[target] = nil } }

    /// A fresh reading of a place: what was changed meanwhile is said before anything is sent.
    public func read(_ record: SiteRecord) {
        for target in gone where record.item(target) == nil { gone.remove(target) }
        for target in Array(edits.keys) { if let now = record.item(target) { catchUp(now) } }
    }

    /// Somebody else's newer words are taken wherever the person hasn't typed their own.
    private func catchUp(_ now: SiteRecorded) {
        guard var edit = edits[now.target], !edit.isSending, now.version != edit.item.version else { return }
        guard edit.isChanged else {
            (edit.item, edit.mine, edit.before, edit.problem) = (now, now.fields, nil, nil)
            edits[now.target] = edit
            return
        }
        // (untouched is whatever would not be sent: a stray space never puts an old value back over a newer one)
        let was = edit.item.fields, sends = edit.change
        var mine = edit.mine
        if sends.kind == nil { mine.kind = now.fields.kind }
        if sends.title == nil { mine.title = now.fields.title }
        if sends.floor == nil { mine.floor = now.fields.floor }
        if sends.note == nil { mine.note = now.fields.note }
        if sends.point == nil { mine.point = now.fields.point }
        if sends.heading == nil { mine.heading = now.fields.heading }
        if sends.category == nil { mine.category = now.fields.category }
        if sends.priority == nil { mine.priority = now.fields.priority }
        (edit.item, edit.mine, edit.before, edit.problem) = (now, mine, was, nil)
        // (it already says what the person wanted, as after an answer that got lost)
        edits[now.target] = edit.isChanged ? edit : nil
        if !edit.isChanged { done += 1 }
    }

    public func save(_ target: SiteTarget, to hub: any SiteHub) async {
        guard var edit = edits[target], !isSending(target), edit.isChanged else { return }
        (edit.isSending, edit.problem) = (true, nil)
        edits[target] = edit
        let sign = sign
        do throws(HubFailure) {
            let answer = try await hub.change(target, edit.change)
            guard sign == self.sign else { return }
            switch answer {
            case .saved:
                edits[target] = nil
                done += 1
            case .removed: lose(target, edit.item.name)
            case .refused(let why): stop(target, .refused(why))
            case .conflict:
                let record = try? await hub.record(at: edit.place)
                guard sign == self.sign else { return }
                edits[target]?.isSending = false
                if let now = record?.item(target) {
                    if !now.canChange { stop(target, .refused(.notAllowed)) }
                    // (the same version said to be another: nothing new to show, and nothing is overwritten)
                    else if now.version == edit.item.version { stop(target, .conflictUnread) }
                    else { catchUp(now) }
                    done += 1
                } else if let record, !record.isPartial {
                    lose(target, edit.item.name)
                } else {
                    stop(target, .conflictUnread)
                }
            }
        } catch {
            guard sign == self.sign else { return }
            stop(target, Self.problem(error))
        }
    }

    /// The person has said yes to removing `item`, as it was shown to them.
    public func remove(_ item: SiteRecorded, at place: SitePlace, from hub: any SiteHub) async {
        let target = item.target
        guard !isSending(target) else { return }
        removals[target] = Removal(item: item, isSending: true)
        let sign = sign
        do throws(HubFailure) {
            let answer = try await hub.remove(target, version: item.version)
            guard sign == self.sign else { return }
            switch answer {
            case .saved, .removed:
                (removals[target], edits[target]) = (nil, nil)
                gone.insert(target)
                done += 1
            case .refused(let why): removals[target] = Removal(item: item, problem: .refused(why))
            case .conflict:
                let record = try? await hub.record(at: place)
                guard sign == self.sign else { return }
                if let now = record?.item(target) {
                    removals[target] = !now.canChange ? Removal(item: now, problem: .refused(.notAllowed))
                        : now.version == item.version ? Removal(item: item, problem: .conflictUnread) : Removal(item: now, isConflict: true)
                    done += 1
                } else if let record, !record.isPartial {
                    lose(target, item.name)
                } else {
                    removals[target] = Removal(item: item, problem: .conflictUnread)
                }
            }
        } catch {
            guard sign == self.sign else { return }
            removals[target] = Removal(item: item, problem: Self.problem(error))
        }
    }

    private static func problem(_ failure: HubFailure) -> Problem {
        switch failure {
        case .unreachable: .noSignal
        case .busy: .noAnswer
        default: .failed(failure)
        }
    }

    private func stop(_ target: SiteTarget, _ problem: Problem) {
        edits[target]?.isSending = false
        edits[target]?.problem = problem
    }

    private func lose(_ target: SiteTarget, _ name: String) {
        (edits[target], removals[target], goneName) = (nil, nil, name)
        gone.insert(target)
        done += 1
    }
}
