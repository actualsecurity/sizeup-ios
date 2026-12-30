import Foundation

/// The one page of the rigs on offer, firehouse by firehouse, in the order and with the ones marked that this person is
/// to see first. Display only: nothing here changes what the hub offers, their primary unit, or what is sent.
public struct RigPage: Hashable, Sendable {
    public struct Tile: Hashable, Sendable, Identifiable {
        public let rig: RigChoice.Rig
        /// Shown large and first: one they starred, or with none of those on offer their primary unit.
        public let isHighlighted: Bool
        /// Highlighted, and the hub's primary unit of theirs: the one that says "Your rig".
        public let isPrimary: Bool
        /// The one drawn very large: the primary, else the first highlighted one on the page.
        public internal(set) var isHuge = false
        public var id: String { rig.id }
    }

    public struct Group: Hashable, Sendable, Identifiable {
        /// Nil: the rigs with no firehouse set.
        public let firehouse: Place?
        /// The highlighted ones first, then the hub's order.
        public internal(set) var tiles: [Tile]
        public var id: String { firehouse?.id ?? "" }
    }

    /// Only firehouses with a rig on offer; those with no firehouse last.
    public let groups: [Group]
    public var isEmpty: Bool { groups.isEmpty }

    /// `primary` and `stars` are board codes; `stars` nil: they have chosen nothing. `duty` and `home` are firehouses' ids.
    public init(_ choice: RigChoice, primary: String?, stars: Set<String>?, duty: String?, home: String?) {
        let offered = Set(choice.rigs.map(\.name))
        let primary = primary.flatMap { $0.isEmpty ? nil : $0 }
        let chosen = stars ?? Set([primary].compactMap(\.self))
        var marked = chosen.intersection(offered)
        // (none of theirs can be had just now: their primary stands in. All stars taken off is their choice: none marked)
        if marked.isEmpty, !chosen.isEmpty, let primary, offered.contains(primary) { marked = [primary] }

        func tile(_ rig: RigChoice.Rig) -> Tile {
            let isMarked = marked.contains(rig.name)
            return Tile(rig: rig, isHighlighted: isMarked, isPrimary: isMarked && rig.name == primary)
        }
        func group(_ firehouse: Place?, _ rigs: [RigChoice.Rig]) -> Group? {
            let tiles = rigs.map(tile)
            let first = tiles.filter(\.isPrimary) + tiles.filter { $0.isHighlighted && !$0.isPrimary }
            return tiles.isEmpty ? nil : Group(firehouse: firehouse, tiles: first + tiles.filter { !$0.isHighlighted })
        }

        let placed = choice.firehouses.compactMap { place in group(place, choice.rigs.filter { $0.place == place.id }) }
        let hasMarked = placed.contains { $0.tiles.contains(where: \.isHighlighted) }
        func rank(_ one: (offset: Int, element: Group)) -> [Int] {
            let tiles = one.element.tiles, id = one.element.firehouse?.id
            return [tiles.contains(where: \.isHighlighted) ? 0 : 1,
                    tiles.contains { $0.rig.name == primary } ? 0 : 1,
                    id == duty ? 0 : 1,
                    // (the company's firehouse counts only where no rig says where to begin)
                    !hasMarked && id == home ? 0 : 1,
                    one.offset]
        }
        let known = Set(choice.firehouses.map(\.id))
        let unplaced = group(nil, choice.rigs.filter { $0.place.map { !known.contains($0) } ?? true })
        var all = placed.enumerated().sorted { rank($0).lexicographicallyPrecedes(rank($1)) }.map(\.element) + [unplaced].compactMap(\.self)
        let tiles = all.enumerated().flatMap { g, group in group.tiles.enumerated().map { (g, $0, $1) } }
        if let (g, t, _) = tiles.first(where: { $0.2.isPrimary }) ?? tiles.first(where: { $0.2.isHighlighted }) { all[g].tiles[t].isHuge = true }
        groups = all
    }

    /// What one tap on a rig says. No firehouse for a rig that has none: nobody chose one.
    public func getting(_ tile: Tile, in group: Group) -> Statement.Getting {
        .init(place: group.firehouse?.id, rig: tile.rig.id)
    }

    /// Who has a rig, in the few words of its tile: "Casey has it", "Casey +1 has it". Nil: nobody has said.
    public static func taken(by members: [Member]) -> String? {
        guard let one = members.first else { return nil }
        return members.count == 1 ? "\(first(one)) has it" : "\(first(one)) +\(members.count - 1) have it"
    }

    /// The rig the person picked, with who else has it: "E99 with Casey". `inFull`: everyone by name, as read out.
    public static func with(_ rig: String, _ members: [Member], inFull: Bool = false) -> String {
        guard let one = members.first else { return rig }
        if inFull { return "\(rig) with \(all(members))" }
        return members.count == 1 ? "\(rig) with \(first(one))" : "\(rig) with \(first(one)) +\(members.count - 1)"
    }

    /// A rig as it is offered in a list of plain buttons: its code first, and first names, as iOS shrinks and cuts the
    /// middle of a long one.
    public static func offered(_ rig: String, _ members: [Member]) -> String {
        members.isEmpty ? rig : "\(rig) · \(list(members.map(first))) \(members.count == 1 ? "has" : "have") it"
    }

    private static func first(_ member: Member) -> String {
        member.name == Member.unnamed ? "Someone" : member.name.split(separator: " ").first.map(String.init) ?? member.name
    }

    private static func all(_ members: [Member]) -> String { list(members.map { $0.name == Member.unnamed ? "Someone" : $0.name }) }

    private static func list(_ names: [String]) -> String { names.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }
}
