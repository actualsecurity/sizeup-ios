import Foundation
import SizeUpKit
import Testing

@Test func theHoursLeftAreWholeAndOnTheSlider() {
    let now = Date(timeIntervalSince1970: 1_767_200_000)
    func left(_ hours: Double) -> Int? { DutyLength.left(until: now.addingTimeInterval(hours * 3600), at: now) }
    #expect(left(2) == 2)
    #expect(left(6.7) == 7)
    #expect(left(0.1) == 1)
    #expect(left(23.9) == 24)
    #expect(left(40) == 24)
    #expect(left(0) == nil)
    #expect(left(-1) == nil)
    #expect(DutyLength.left(until: nil, at: now) == nil)
    for hours in DutyLength.range { #expect(DutyLength.left(until: DutyLength.end(after: hours, from: now), at: now) == hours) }
    #expect(DutyLength.range.contains(DutyLength.usual))
    #expect(DutyLength.said(1) == "1 hour")
    #expect(DutyLength.said(12) == "12 hours")
}
