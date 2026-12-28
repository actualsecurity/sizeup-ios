#if DEBUG
import SizeUpKit
import UIKit

/// Stands where the hub will, with invented things, so that the screens can be built and tried before the hub serves
/// them. Debug builds only, and only when `SIZEUP_SITE` asks: "on", or "nosignal" (says what may be added, and nothing
/// else gets through), "read" (someone who may not add), "near" (the spot is in no building, so it asks which),
/// "changed" (somebody else changes what one first tries to change) or "drops" (it reads, and no change gets through). Its
/// kinds and answers follow the hub's handler (sizeup#1345, #1367).
/// What it is sent it keeps between runs; `SIZEUP_SITE_FRESH` clears that, and what waits.
actor SiteStandIn: SiteHub {
    private let isSignal: Bool
    private let mayAdd: Bool
    private let isNear: Bool
    private let isChangedByOthers: Bool
    private let drops: Bool
    /// Changed and removed in this run.
    private var changes: [SiteTarget: SiteChange] = [:]
    private var removed: Set<SiteTarget> = []
    private var others: [SiteTarget: SiteChange] = [:]
    private static let key = "site-stand-in"

    init?(_ mode: String?) {
        guard let mode else { return nil }
        isSignal = mode != "nosignal"
        mayAdd = mode != "read"
        isNear = mode == "near"
        (isChangedByOthers, drops) = (mode == "changed", mode == "drops")
        if ProcessInfo.processInfo.environment["SIZEUP_SITE_FRESH"] != nil {
            UserDefaults.standard.removeObject(forKey: Self.key)
            SiteShelf.onThisPhone.empty()
        }
    }

    private var taken: [SiteItem] {
        UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([SiteItem].self, from: $0) } ?? []
    }

    /// As the hub's spec has them (sizeup#1345).
    private static let floorPlan = SiteDocumentKind("floor_plan", name: "Floor plan")

    /// The hub's `/me`: an invented person, and `site_info`, where no offer stands for `add` false.
    func me() throws(HubFailure) -> SiteMe {
        guard mayAdd else { return SiteMe(person: "invented", offer: nil) }
        // (with no signal it still says what may be added, until something waits to be sent)
        if !isSignal, (try? SiteShelf.onThisPhone.contents().items.isEmpty) == false { throw .unreachable }
        return SiteMe(person: "invented", offer: SiteOffer(points: ["knox_box", "fdc", "standpipe_riser", "standpipe_connection", "sprinkler_valve", "alarm_panel", "gas_shutoff",
                           "electric_shutoff", "water_shutoff", "elevator", "stairs", "entrance", "electrical_room", "utility_room",
                           "roof_access", "gate_access", "hazmat_storage", "solar_disconnect", "hazard", "other"].map { SitePointKind($0) },
                  documents: [.photo, Self.floorPlan, SiteDocumentKind("site_plan", name: "Site plan"), SiteDocumentKind("preplan", name: "Pre-plan sheet"),
                              SiteDocumentKind("other", name: "Other")],
                  notes: [SiteNoteKind("access", name: "Access"), SiteNoteKind("hazard", name: "Hazard"), SiteNoteKind("other", name: "Other")]))
    }

    func record(at place: SitePlace) throws(HubFailure) -> SiteRecord {
        guard isSignal else { throw .unreachable }
        // (next door: east of about 30 m from the invented spot it is another building)
        let isNext = place.longitude > -73.49965
        func near(_ north: Double, _ east: Double) -> Point { Point(latitude: place.latitude + north, longitude: place.longitude + east) }
        let address = place.address.isEmpty ? (isNext ? "200 Example Ave" : "100 Example Ave") : place.address
        var record = SiteRecord(
            address: address,
            points: [.init(id: "1", kind: SitePointKind("knox_box"), label: "Front door", floor: "1", note: "Left of the front door", point: near(0.0001, -0.0001), canChange: mayAdd)],
            photos: [.init(id: "photo-1", title: "Rear door", floor: "1", point: near(-0.0002, 0.0002), heading: 0, canChange: mayAdd)],
            plans: [.init(id: "plan-1", title: "Ground floor", floor: "1")])
        record.building = SiteBuilding(
            label: record.address, match: isNear ? .nearest : .inside,
            outline: [[near(-0.00012, -0.00016), near(-0.00012, 0.00016), near(0.00012, 0.00016), near(0.00012, -0.00016)]],
            choices: [SiteChoice(id: isNext ? "next" : "building", label: record.address), SiteChoice(id: "point", label: "Not on the map", spot: true)])
        for item in taken where abs(item.place.latitude - place.latitude) < 0.002 && abs(item.place.longitude - place.longitude) < 0.002 {
            switch item.what {
            case .note(let kind, let priority): record.notes.append(.init(id: item.id, category: kind, text: item.note, priority: priority, canChange: mayAdd))
            case .point(let kind): record.points.append(.init(id: item.id, kind: kind, floor: item.floor, note: item.note, point: item.spot, canChange: mayAdd))
            case .photo(_, let heading): record.photos.append(.init(id: item.id, title: item.sentTitle, floor: item.floor, note: item.note, point: item.spot, heading: heading, canChange: mayAdd))
            case .plan: record.plans.append(.init(id: item.id, title: item.sentTitle, floor: item.floor))
            }
        }
        record.notes = record.notes.compactMap { was in
            guard !removed.contains(was.recorded.target) else { return nil }
            let now = changed(was.recorded)
            return .init(id: was.id, category: now.fields.category ?? was.category, text: now.fields.note, priority: now.fields.priority ?? was.priority,
                         version: now.version, canChange: was.canChange)
        }
        record.points = record.points.compactMap { was in
            let target = was.recorded.target
            guard !removed.contains(target) else { return nil }
            let now = changed(was.recorded)
            return .init(id: was.id, kind: now.fields.kind ?? was.kind, label: was.label, floor: now.fields.floor, note: now.fields.note,
                         point: now.fields.point, version: now.version, canChange: was.canChange)
        }
        record.photos = record.photos.compactMap { was in
            guard !removed.contains(was.recorded.target) else { return nil }
            let now = changed(was.recorded)
            return .init(id: was.id, title: now.fields.title, floor: now.fields.floor, note: now.fields.note, point: now.fields.point,
                         heading: now.fields.heading, version: now.version, canChange: was.canChange)
        }
        record.plans.removeAll { removed.contains($0.recorded.target) }
        return record
    }

    /// As somebody else, then this person, left it.
    private func changed(_ item: SiteRecorded) -> SiteRecorded {
        var fields = item.fields, version = item.version
        for change in [others[item.target], changes[item.target]].compactMap({ $0 }) {
            if let kind = change.kind { fields.kind = kind }
            if let title = change.title { fields.title = title }
            if let floor = change.floor { fields.floor = floor }
            if let note = change.note { fields.note = note }
            if let point = change.point { fields.point = point }
            if let heading = change.heading { fields.heading = heading }
            if let category = change.category { fields.category = category }
            if let priority = change.priority { fields.priority = priority }
            version = change.version + 1
        }
        return SiteRecorded(target: item.target, version: version, canChange: item.canChange, fields: fields, kindName: item.kindName)
    }

    func change(_ target: SiteTarget, _ change: SiteChange) throws(HubFailure) -> SiteChangeAnswer {
        guard isSignal, !drops else { throw .unreachable }
        if isChangedByOthers, others[target] == nil {
            others[target] = SiteChange(version: change.version, note: "Moved inside the lobby")
            return .conflict
        }
        var all = changes[target] ?? change
        all.version = change.version
        all.kind = change.kind ?? all.kind
        (all.title, all.floor, all.note) = (change.title ?? all.title, change.floor ?? all.floor, change.note ?? all.note)
        all.point = change.point ?? all.point
        (all.category, all.priority) = (change.category ?? all.category, change.priority ?? all.priority)
        if let heading = change.heading { all.heading = .some(heading) }
        changes[target] = all
        return .saved
    }

    func remove(_ target: SiteTarget, version _: Int) throws(HubFailure) -> SiteChangeAnswer {
        guard isSignal, !drops else { throw .unreachable }
        removed.insert(target)
        return .saved
    }

    func picture(_: String) async throws(HubFailure) -> Data {
        guard isSignal else { throw .unreachable }
        return await Self.invented("Invented photo")
    }

    func document(_: String) async throws(HubFailure) -> Data {
        guard isSignal, let pdf = SitePicture.pdf([await Self.invented("Invented plan")]) else { throw .unreachable }
        return pdf
    }

    /// The same id adds once. One who may not add is refused, whatever the app has kept.
    func send(_ item: SiteItem, file _: Data?) throws(HubFailure) -> SiteAnswer {
        guard isSignal else { throw .unreachable }
        guard mayAdd else { return .refused(.notAllowed) }
        if isNear, item.choice == nil { return .refused(.building) }
        let all = taken.filter { $0.id != item.id } + [item]
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key)
        return .taken
    }

    /// A drawing that says it is made up.
    @MainActor static func invented(_ words: String) -> Data {
        let size = CGSize(width: 800, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.fill(CGRect(x: 250, y: 150, width: 300, height: 400))
            (words as NSString).draw(at: CGPoint(x: 260, y: 60), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 44), .foregroundColor: UIColor.black])
        }
    }
}
#endif
