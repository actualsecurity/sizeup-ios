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
    let two = answers.prefix(2).map(\.member)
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

// MARK: - the groups of a hub that says who drives

private func grouped(drives: Bool?, _ rigs: [String], others: [String], primary: String? = nil, stars: Set<String>? = nil) throws -> RigPage {
    var offer = try choice(rigs)
    offer.drives = drives
    offer.others = try choice(others).rigs
    return RigPage(offer, primary: primary, stars: stars, duty: nil, home: nil)
}

private func rest(_ page: RigPage) -> [String] { page.others.map { ($0.firehouse?.id ?? "-") + ":" + $0.tiles.map(\.rig.name).joined(separator: ",") } }

@Test func aHubThatDoesNotSayWhoDrivesHasThePageAsBefore() throws {
    let page = try grouped(drives: nil, ["E60@a"], others: ["R90@b"], primary: "E60")
    #expect(page.kind == .all && page.others.isEmpty && !page.opensOthers(picked: "id-R90"))
    #expect(page.heading(page.groups[0]) == "Example Station a")
}

@Test func whoDrivesNoneSeesTheCompanysRigsWithTheMainOneLargeAndTheRestClosed() throws {
    let page = try grouped(drives: false, ["E60@a", "E77@a", "U99@a"], others: ["TL9@c", "R90@b", "B1@-"], primary: "U99", stars: ["E77"])
    #expect(shape(page) == ["a:E60!,E77,U99"])                        // (the hub's first, whatever they starred)
    #expect(page.groups[0].tiles[0].isHuge && page.heading(page.groups[0]) == "Your company · Example Station a")
    #expect(rest(page) == ["b:R90", "c:TL9", "-:B1"])
    #expect(!page.others.flatMap(\.tiles).contains { $0.isHighlighted || $0.isHuge })
    #expect(!page.opensOthers(picked: nil) && !page.opensOthers(picked: "id-E60"))
    #expect(page.opensOthers(picked: "id-R90"))
}

@Test func withNoRigsAndNoCompanyTheRestAreShownWithNoRowToOpen() throws {
    let page = try grouped(drives: false, [], others: ["E60@a", "R90@b"])
    #expect(page.isOthersOnly && !page.isEmpty && rest(page) == ["a:E60", "b:R90"])
    #expect(try !grouped(drives: true, [], others: ["R90@b"]).isOthersOnly)        // (a driver keeps the row, open)
    #expect(try !grouped(drives: false, ["E60@a"], others: ["R90@b"]).isOthersOnly)
    #expect(try !grouped(drives: nil, [], others: []).isOthersOnly)
}

@Test func respondingWithTheRigWithNoneOfTheirOwnIsAsCrew() throws {
    let offer = try choice(["E60@a"])
    let others = try choice(["R90@b"]).rigs
    func said(_ drives: Bool?, _ scene: [RigChoice.Rig]?, _ rest: [RigChoice.Rig]) -> Bool {
        var one = offer
        (one.drives, one.sceneRigs, one.sceneOthers) = (drives, scene, rest)
        return one.isSceneCrewOnly
    }
    #expect(said(false, [], others))
    #expect(!said(true, [], others) && !said(nil, [], others) && !said(false, offer.rigs, others))
    #expect(!said(false, [], []) && !said(false, nil, others))
}

@Test func aDriversRigsAreOnTopByFirehouseAndTheRestAsCrew() throws {
    let page = try grouped(drives: true, ["E60@a", "R90@b"], others: ["TL9@c"], primary: "E60")
    #expect(page.kind == .driver && shape(page) == ["a:E60!", "b:R90"] && rest(page) == ["c:TL9"])
    #expect(page.heading(page.groups[1]) == "You drive · Example Station b")
}

@Test func withNothingOnTopTheRestIsOpenFromTheStart() throws {
    for drives in [true, false] {
        let page = try grouped(drives: drives, [], others: ["R90@b"])
        #expect(!page.isEmpty && page.opensOthers(picked: nil))
    }
    #expect(try grouped(drives: false, [], others: []).isEmpty)
}

/// Answers on one rig, in the hub's order of picking; `crew` as the hub says it.
private func coming(_ answers: [(String, String, Bool?)], mine: Int? = nil) async throws -> Coming {
    var json = try fixture("ResponseList")
    let one = try #require((json["items"] as? [[String: Any]])?.first)
    json["items"] = answers.enumerated().map { at, answer -> [String: Any] in
        var item = one
        item["person"] = ["id": answer.0, "name": answer.1, "callsign": ""]
        item["rig"] = ["id": "id-E60", "name": "E60"]
        item["updated_at"] = 100 + at
        return item
    }
    json["mine"] = NSNull()
    var list = try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().coming(to: "1")
    for at in list.answers.indices { list.answers[at].crew = answers.first { $0.0 == list.answers[at].id }?.2 }
    list.mine = mine.map { list.answers[$0] }
    return list
}

@Test func theTileSaysTheDriverAsTheHubSaysAndNotByWhoWasFirst() async throws {
    let riding = try grouped(drives: false, ["E60@a"], others: []), driving = try grouped(drives: true, ["E60@a"], others: [])
    let list = try await coming([("1", "Alex Sample", true), ("2", "Casey Example", nil)])
    #expect(riding.holding("id-E60", in: list).words == "Casey is driving")
    #expect(riding.holding("id-E60", in: list).spoken == ["Alex Sample is crew", "Casey Example is driving"])
    #expect(driving.holding("id-E60", in: list).words == "Casey has it")
    // (a narrow tile has the name alone, by a mark for a person: #132)
    #expect(riding.holding("id-E60", in: list).name == "Casey" && driving.holding("id-E60", in: list).name == "Casey")
    #expect(list.answers.filter(list.isCrew).map(\.member.name) == ["Alex Sample"])
}

@Test func aRigOnlyCrewHaveHasNoDriverYet() async throws {
    let riding = try grouped(drives: false, ["E60@a"], others: [])
    #expect(riding.holding("id-E60", in: try await coming([("1", "Alex Sample", true)])).words == "No driver yet")
    #expect(riding.holding("id-E60", in: try await coming([("1", "Alex Sample", true)])).name == nil)
    // (the person's own counts for having one, and is not said on the tile)
    #expect(riding.holding("id-E60", in: try await coming([("1", "Alex Sample", nil), ("2", "Casey Example", true)], mine: 0)).words == nil)
    #expect(riding.holding("id-E60", in: try await coming([])).words == nil)
}

// MARK: - the three hubs the app meets

/// The spec's answers to a call as each sends them, both people on E99, Alex's answer the earlier. `lists`: the hub has
/// drivers' lists; `crew`: whom it calls crew, nil for a hub that calls nobody that.
private func met(lists: Bool, crew: Int?) async throws -> (coming: Coming, page: RigPage) {
    var json = try fixture("ResponseList")
    var choice = try #require(json["rig_choice"] as? [String: Any]), items = try #require(json["items"] as? [[String: Any]])
    if !lists {
        choice["rigs"] = try #require(choice["rigs"] as? [[String: Any]]) + #require(choice["others"] as? [[String: Any]])
        (choice["drives"], choice["from_list"], choice["others"]) = (nil, nil, nil)
    }
    for at in items.indices { items[at]["crew"] = at == crew ? true : nil }
    (json["rig_choice"], json["items"], json["mine"]) = (choice, items, NSNull())
    let coming = try await FakeHub(200, JSONSerialization.data(withJSONObject: json)).client().coming(to: "1")
    return (coming, RigPage(try #require(coming.rigChoice), primary: "E99", stars: nil, duty: nil, home: nil))
}

private func crewNames(_ coming: Coming) -> [String] { coming.answers.filter(coming.isCrew).map(\.member.name) }

@Test func fromTodaysHubThePageAndWhoIsCrewAreAsBefore() async throws {
    let (coming, page) = try await met(lists: false, crew: nil)
    #expect(page.kind == .all && page.others.isEmpty && !page.isOthersOnly)
    #expect(page.groups.flatMap { $0.tiles.map(\.rig.name) } == ["E99", "L99", "U99"])
    #expect(page.heading(page.groups[0]) == "Example Engine Co. 1")
    #expect(page.holding("3", in: coming).words == "Alex +1 have it")
    #expect(page.holding("3", in: coming).spoken == ["Alex Sample E99 has it", "Robin Sample has it"])
    #expect(crewNames(coming) == ["Robin Sample"])                        // (by the answers' times)
}

@Test func fromAHubThatOnlySaysWhoIsCrewThePageIsAsBeforeAndTheCrewAreTheHubs() async throws {
    let (coming, page) = try await met(lists: false, crew: 0)
    #expect(page.kind == .all && page.others.isEmpty)
    #expect(page.groups.flatMap { $0.tiles.map(\.rig.name) } == ["E99", "L99", "U99"])
    #expect(page.holding("3", in: coming).words == "Alex +1 have it")
    #expect(crewNames(coming) == ["Alex Sample"])                         // (whoever picked first, if the hub says so)
}

@Test func fromAHubWithDriverListsThePageIsGroupedAndSaysWhoDrives() async throws {
    let (coming, page) = try await met(lists: true, crew: 1)
    #expect(page.kind == .driver && page.groups.flatMap { $0.tiles.map(\.rig.name) } == ["E99", "L99"])
    #expect(page.others.flatMap { $0.tiles.map(\.rig.name) } == ["U99"])
    #expect(page.holding("3", in: coming).words == "Alex has it")
    #expect(page.holding("3", in: coming).spoken == ["Alex Sample E99 has it", "Robin Sample is crew"])
    #expect(crewNames(coming) == ["Robin Sample"])
}

@Test func theStationsPutTheCompanysByItselfAndKeepTheHubsOrder() throws {
    let offer = try choice([], houses: ["a", "b", "c"])
    let mine = offer.stations(home: "b")
    #expect(mine.own?.id == "b" && mine.others.map(\.id) == ["a", "c"])
    // No company, or one whose firehouse is not among them: none stands out, none is lost.
    for home in [nil, "z"] as [String?] {
        let all = offer.stations(home: home)
        #expect(all.own == nil && all.others.map(\.id) == ["a", "b", "c"])
    }
}
