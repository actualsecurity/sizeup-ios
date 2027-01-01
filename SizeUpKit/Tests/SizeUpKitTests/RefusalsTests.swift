import Testing
@testable import SizeUpKit

@Test func aTapJustAfterAMoveIsSaidAndSaidAgainWhenRepeated() {
    var refused = Refusals()
    var may = refused.takes("a", isSettling: true)
    #expect(!may && refused.key == "a")
    let first = refused.count
    may = refused.takes("a", isSettling: true)
    #expect(!may && refused.count > first)
    may = refused.takes("a", isSettling: false)
    #expect(may && refused.key == nil)
}

@Test func aFingerOnAButtonThatMovesAwayIsTold() {
    var refused = Refusals()
    refused.press("a", isDown: true)
    refused.buttonsMoved()
    #expect(refused.key == "a")
    refused.quiet()                                              // (a long hold: it has gone from the button)
    refused.press("a", isDown: false)                            // (lifted beside it: no action comes)
    #expect(refused.key == "a")
}

@Test func nothingIsSaidOfAPressWithNoMoveNorOfAMoveWithNoPress() {
    var refused = Refusals()
    refused.press("a", isDown: true)
    refused.press("a", isDown: false)
    refused.buttonsMoved()
    #expect(refused.key == nil && refused.count == 0)
    // (the action itself moved them: "Change" is not told off for what it did)
    refused.press("b", isDown: true)
    let may = refused.takes("b", isSettling: false)
    #expect(may)
    refused.buttonsMoved()
    #expect(refused.key == nil)
}
