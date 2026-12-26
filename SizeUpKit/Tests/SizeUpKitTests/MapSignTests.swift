import Testing
@testable import SizeUpKit

private func hydrant(_ status: Hydrant.Status = .inService, _ grade: Hydrant.Grade = .tested("A"), feet: Int? = 210) -> Hydrant {
    Hydrant(id: "h", number: "EX-1", status: status, grade: grade, gallonsPerMinute: nil,
            lay: feet.map { .init(feet: $0, path: []) }, straightFeet: 100, point: Point(latitude: 41.5, longitude: -73.5))
}

@Test func aTestedHydrantShowsItsHoseAndClass() {
    let sign = HydrantSign(hydrant(), isLeast: true)
    #expect(sign.words == "210 ft A" && sign.rating == "A" && sign.isLeast && !sign.isAssumed && !sign.isRestricted && !sign.isOut)
}

@Test(arguments: [Hydrant.Status.outOfService, .dry]) func oneThatGivesNoWaterSaysSoInWords(status: Hydrant.Status) {
    let sign = HydrantSign(hydrant(status, .assumed("C"), feet: nil), isLeast: true)
    #expect(sign.isOut && sign.words == (status == .dry ? "DRY" : "OOS"))
    #expect(sign.rating == nil && !sign.isAssumed && !sign.isLeast && !sign.isRestricted)
}

@Test(arguments: [Hydrant.Status.restricted, .other("frozen")]) func aDoubtfulOneIsMarked(status: Hydrant.Status) {
    let sign = HydrantSign(hydrant(status), isLeast: false)
    #expect(sign.isRestricted && !sign.isOut && sign.words == "⚠\u{FE0E} 210 ft A")
}

@Test func anAssumedOrUnknownClassIsToldApart() {
    let assumed = HydrantSign(hydrant(.notKnown, .assumed("C"), feet: 330), isLeast: false)
    #expect(assumed.isAssumed && assumed.words == "330 ft C?" && !assumed.isRestricted)
    let unknown = HydrantSign(hydrant(.inService, .notKnown, feet: nil), isLeast: false)
    #expect(unknown.rating == nil && !unknown.isAssumed && unknown.words == "no route")
}

@Test func everyKindOfPrePlanPointHasItsOwnMark() {
    for kind in PreplanKind.allCases { #expect(PreplanKind(code: kind.rawValue) == kind) }
    #expect(PreplanKind(code: "knox_box") == .knoxBox && PreplanKind(code: "fdc") == .fdc && PreplanKind(code: "standpipe_riser") == .standpipeRiser)
    #expect(PreplanKind(code: "something_new") == .other)
}
