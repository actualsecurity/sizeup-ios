import Foundation
import SizeUpAPI
import Testing
@testable import SizeUpKit

/// The offer: rigs as "code@firehouse", "-" for none set. Firehouses a, b, c in the hub's order.
private func choice(_ rigs: [String], isOwnList: Bool = false, houses: [String] = ["a", "b", "c"]) throws -> RigChoice {
    let json: [String: Any] = [
        "from_list": isOwnList, "places": houses.map { ["id": $0, "name": "Example Station \($0)"] },
        "rigs": rigs.map { one -> [String: Any] in
            let parts = one.split(separator: "@", maxSplits: 1).map(String.init)
            return ["id": "id-\(parts[0])", "name": parts[0], "title": "", "kind": "engine", "spare": false, "due": false, "place_id": parts[1] == "-" ? NSNull() : parts[1] as Any]
        },
    ]
    return RigChoice(try JSONDecoder().decode(Components.Schemas.RigChoice.self, from: JSONSerialization.data(withJSONObject: json)))
}

private let usual = ["E60@a", "L31@a", "U99@a", "R90@b", "E77@c", "TL9@c"]

/// The page in short: a group a word, "*" highlighted, "!" the one that says "Your rig".
private func shape(_ page: RigPage) -> [String] {
    page.groups.map { group in
        (group.firehouse?.id ?? "-") + ":" + group.tiles.map { $0.rig.name + ($0.isPrimary ? "!" : $0.isHighlighted ? "*" : "") }.joined(separator: ",")
    }
}

private func page(_ rigs: [String] = usual, primary: String? = "E60", stars: Set<String>? = nil, duty: String? = nil, home: String? = nil,
                  houses: [String] = ["a", "b", "c"]) throws -> RigPage {
    RigPage(try choice(rigs, houses: houses), primary: primary, stars: stars, duty: duty, home: home)
}

@Test func withNothingChosenThePrimaryUnitIsHighlightedAndItsFirehouseComesFirst() throws {
    #expect(shape(try page(primary: "E77")) == ["c:E77!,TL9", "a:E60,L31,U99", "b:R90"])
    #expect(shape(try page(primary: "E77", duty: "b")) == ["c:E77!,TL9", "b:R90", "a:E60,L31,U99"])
}

@Test func severalStarsAreEachHighlightedInTheirOwnFirehouse() throws {
    let two = try page(stars: ["U99", "TL9", "R90"], duty: "c")
    // (their primary is not starred any more: a tile like any other, though its firehouse stays first of the starred)
    #expect(shape(two) == ["a:U99*,E60,L31", "c:TL9*,E77", "b:R90*"])
    // With the primary among them: its firehouse first, then duty, then the hub's order.
    #expect(shape(try page(stars: ["E60", "R90", "TL9"], duty: "c")) == ["a:E60!,L31,U99", "c:TL9*,E77", "b:R90*"])
    #expect(shape(try page(primary: "E60", stars: ["TL9", "R90"])) == ["b:R90*", "c:TL9*,E77", "a:E60,L31,U99"])
    // Two in one firehouse: the primary first.
    #expect(shape(try page(primary: "U99", stars: ["E60", "U99"]))[0] == "a:U99!,E60*,L31")
}

@Test func starsNotOnOfferLeaveThePrimaryHighlightedAndWithoutItNone() throws {
    // (out of service, on another call, or off their driver list: the hub leaves it out, whatever the reason)
    #expect(shape(try page(stars: ["E61"])) == ["a:E60!,L31,U99", "b:R90", "c:E77,TL9"])
    #expect(shape(try page(primary: "E61", stars: ["X1"], duty: "b", home: "c")) == ["b:R90", "c:E77,TL9", "a:E60,L31,U99"])
    #expect(shape(try page(primary: "E61", home: "c")) == ["c:E77,TL9", "a:E60,L31,U99", "b:R90"])
}

@Test func oneRigIsHugeThePrimaryElseTheFirstStarredOnThePage() throws {
    func huge(_ page: RigPage) -> [String] { page.groups.flatMap(\.tiles).filter(\.isHuge).map(\.rig.name) }
    #expect(huge(try page()) == ["E60"])
    #expect(huge(try page(stars: ["TL9", "R90", "E60"])) == ["E60"])
    #expect(huge(try page(stars: ["TL9", "R90"])) == ["R90"])
    #expect(huge(try page(["R90@b", "U99@-"], primary: "U99", stars: ["R90", "U99"])) == ["U99"])
    #expect(try huge(page(primary: nil)).isEmpty && huge(page(stars: [])).isEmpty)
}

@Test func aStarForARigNobodyKnowsChangesNothingElse() throws {
    #expect(try shape(page(stars: ["E60", "NOPE"])) == shape(page()))
}

@Test func allStarsTakenOffHighlightsNone() throws {
    #expect(shape(try page(stars: [], home: "b")) == ["a:E60,L31,U99", "b:R90", "c:E77,TL9"])
}

@Test func withNoPrimaryUnitDutyThenTheCompanyThenTheHubsOrder() throws {
    #expect(shape(try page(primary: nil)) == ["a:E60,L31,U99", "b:R90", "c:E77,TL9"])
    #expect(shape(try page(primary: "", duty: "c", home: "b")) == ["c:E77,TL9", "b:R90", "a:E60,L31,U99"])
}

@Test func aFirehouseWithNothingOnOfferHasNoGroupAndThoseWithNoFirehouseComeLast() throws {
    #expect(shape(try page(["U99@-", "R90@b", "M1@gone"], primary: "U99")) == ["b:R90", "-:U99!,M1"])
    #expect(shape(try page(["E60@a"], houses: ["a"])) == ["a:E60!"])
    #expect(try page([]).isEmpty)
}

@Test func twelveRigsAreAllThereOnce() throws {
    let many = (1...12).map { "E\($0)@\(["a", "b", "c"][$0 % 3])" }
    let all = try page(many, primary: "E7", stars: ["E7", "E2", "E12"])
    #expect(all.groups.flatMap(\.tiles).count == 12 && Set(all.groups.flatMap(\.tiles).map(\.id)).count == 12)
    #expect(all.groups.flatMap(\.tiles).filter(\.isHighlighted).map(\.rig.name).sorted() == ["E12", "E2", "E7"])
    #expect(all.groups[0].tiles[0].rig.name == "E7")
}

@Test func aTapSendsTheRigWithItsFirehouseAndNoneForARigWithout() throws {
    let all = try page(["R90@b", "U99@-"], duty: "c", home: "a")
    #expect(all.getting(all.groups[0].tiles[0], in: all.groups[0]) == .init(place: "b", rig: "id-R90"))
    // (nobody chose a firehouse for it: not where they are on duty, not their company's)
    #expect(all.getting(all.groups[1].tiles[0], in: all.groups[1]) == .init(place: nil, rig: "id-U99"))
}

@Test func whoHasARigIsSaidInAFewWords() async throws {
    let answers = try await FakeHub(200, JSONSerialization.data(withJSONObject: fixture("ResponseList"))).client().coming(to: "1042").answers
    let two = answers.map(\.member)
    #expect(RigPage.taken(by: []) == nil)
    #expect(RigPage.taken(by: [two[0]]) == "Alex has it")
    #expect(RigPage.taken(by: two)?.hasPrefix("Alex +1") == true)
}

// MARK: - what is kept

private func rig(_ name: String, _ kind: String = "engine", out: String = "") throws -> Rig {
    let json = try fixture("Unit").merging(["id": "id-\(name)", "name": name, "kind": kind, "board": "main", "status": "AV", "state": "available",
                                            "out_of_service": out, "incident_ids": [String]()]) { $1 }
    return Rig(try JSONDecoder().decode(Components.Schemas.Unit.self, from: JSONSerialization.data(withJSONObject: json)), names: .bundled)
}

private func offer(_ rigs: [String], isOwnList: Bool = true) async throws -> Coming {
    var json = try fixture("ResponseList")
    json["rig_choice"] = ["from_list": isOwnList, "places": [[String: Any]](), "rigs": rigs.map {
        ["id": "id-\($0)", "name": $0, "title": "", "kind": "engine", "spare": false, "due": false, "place_id": NSNull()] as [String: Any]
    }] as [String: Any]
    return try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().coming(to: "1042")
}

private func file() -> KeptFile<RigStars.Kept> {
    KeptFile(FileManager.default.temporaryDirectory.appending(path: "stars-\(UUID().uuidString)/rig-stars.json"))
}

@MainActor @Test func starsAreKeptUntilSignOutAndNeverForAnotherPerson() throws {
    let kept = file(), stars = RigStars(file: kept)
    stars.signedIn(as: "12")
    #expect(stars.stars == nil)
    stars.star("L31", true, primary: "E60")
    #expect(stars.stars == ["E60", "L31"])
    stars.star("E60", false, primary: "E60")
    #expect(RigStars(file: kept).stars == ["L31"])
    stars.reset()
    #expect(RigStars(file: kept).stars == nil)
    stars.star("L31", true, primary: "E60")
    let next = RigStars(file: kept)
    next.signedIn(as: "13")
    #expect(next.stars == nil)
    next.star("L31", true, primary: nil)
    next.forget()
    #expect(try RigStars(file: kept).stars == nil && kept.read() == nil)
}

@MainActor @Test func aFileThatCannotBeReadIsNotTakenForAnEmptyOne() throws {
    let kept = file()
    RigStars(file: kept).star("L31", true, primary: "E60")
    // (as before the phone's first unlock: there, and not to be read)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: kept.url.path)
    let early = RigStars(file: kept)
    early.star("R90", true, primary: "E60")
    early.signedIn(as: "12")
    if FileManager.default.fileExists(atPath: kept.url.path) { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.url.path) }
    #expect(RigStars(file: kept).stars == ["E60", "L31"])
}

@MainActor @Test func settingsListsWhatTheyDriveAlsoWhileItCannotBeHad() async throws {
    let stars = RigStars(file: nil)
    #expect(stars.listed(primary: "E60", board: []) == ["E60"] && stars.isAsked == nil)
    let board = [try rig("E60"), try rig("L31"), try rig("R90"), try rig("C1", "chief")]
    stars.saw(try await offer(["L31", "R90"]), board: board)
    #expect(stars.listed(primary: "E60", board: board) == ["E60", "L31", "R90"])
    // R90 goes out of service and is not offered: still theirs. L31 is free and not offered: not theirs any more.
    let later = [try rig("E60"), try rig("L31"), try rig("R90", out: "Pump test")]
    stars.saw(try await offer([]), board: later)
    #expect(stars.listed(primary: "E60", board: later) == ["E60", "R90"])
    // A star stays listed whatever is offered.
    stars.star("L31", true, primary: "E60")
    #expect(stars.listed(primary: "E60", board: later) == ["E60", "L31", "R90"])
}

@MainActor @Test func withNoDriverListSettingsListsEveryRigButTheChiefsCars() async throws {
    let stars = RigStars(file: nil), board = [try rig("E60"), try rig("R90", out: "Pump test"), try rig("C1", "chief")]
    stars.saw(try await offer(["E60"], isOwnList: false), board: board)
    #expect(stars.listed(primary: nil, board: board) == ["E60", "R90"])
}
