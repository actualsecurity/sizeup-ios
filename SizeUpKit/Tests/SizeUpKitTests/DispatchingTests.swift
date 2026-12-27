import Foundation
import Testing
@testable import SizeUpKit

@Test func whoIsDispatchingIsRead() {
    let ours = Dispatching(mode: "pcfd", label: "PCFD is dispatching", since: 1767225000)
    #expect(ours?.who == .pcfd)
    #expect(ours?.words == "PCFD is dispatching")
    #expect(ours?.since == Date(timeIntervalSince1970: 1767225000))
    let theirs = Dispatching(mode: "60control", label: "60 Control is dispatching", since: nil)
    #expect(theirs?.who == .sixtyControl)
    #expect(theirs?.since == nil)
}

@Test func aModeThisVersionDoesNotKnowSaysNothing() {
    #expect(Dispatching(mode: "another", label: "Another is dispatching", since: nil) == nil)
    #expect(Dispatching(mode: "pcfd", label: "", since: nil) == nil)
}
