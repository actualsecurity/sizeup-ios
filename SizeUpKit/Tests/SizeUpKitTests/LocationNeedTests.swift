import Testing
@testable import SizeUpKit

@Test func onlyWhatThePersonCanMendIsSaid() {
    #expect(LocationNeed(isAsked: false, isAllowed: false, isAlways: false, isPrecise: false) == nil)
    #expect(LocationNeed(isAsked: true, isAllowed: false, isAlways: false, isPrecise: true) == .allowed)
    #expect(LocationNeed(isAsked: true, isAllowed: true, isAlways: false, isPrecise: false) == .always)
    #expect(LocationNeed(isAsked: true, isAllowed: true, isAlways: true, isPrecise: false) == .precise)
    #expect(LocationNeed(isAsked: true, isAllowed: true, isAlways: true, isPrecise: true) == nil)
}
