import Testing
@testable import SizeUpKit

@Test func onlyWhatThePersonCanMendIsSaid() {
    #expect(LocationNeed(isAsked: false, isAllowed: false, isAlways: false, isPrecise: false) == nil)
    #expect(LocationNeed(isAsked: true, isAllowed: false, isAlways: false, isPrecise: true) == .allowed)
    #expect(LocationNeed(isAsked: true, isAllowed: true, isAlways: false, isPrecise: false) == .always)
    #expect(LocationNeed(isAsked: true, isAllowed: true, isAlways: true, isPrecise: false) == .precise)
    #expect(LocationNeed(isAsked: true, isAllowed: true, isAlways: true, isPrecise: true) == nil)
}

@Test func whatIOSReportsOfRefreshIsReadWithLowPowerModeAndAManagedPhoneApart() {
    func read(_ available: Bool, _ restricted: Bool = false, _ lowPower: Bool = false) -> BackgroundRefresh {
        BackgroundRefresh(isAvailable: available, isRestricted: restricted, isLowPower: lowPower)
    }
    #expect(read(true) == .on && read(false) == .off)
    // (Low Power Mode: not taken for the person's own switch)
    #expect(read(false, false, true) == .lowPower && read(true, false, true) == .lowPower)
    // (nothing they can change, whatever else is so)
    #expect(read(false, true) == .restricted && read(false, true, true) == .restricted)
}

@Test func oneThingIsAskedAtATimeLocationFirstAndNothingOfWhoSwitchedItOff() {
    func lack(on: Bool = true, _ location: LocationNeed? = nil, _ refresh: BackgroundRefresh = .off) -> DutyLack? {
        DutyLack(isOn: on, location: location, refresh: refresh)
    }
    #expect(lack(.precise) == .location(.precise) && lack(.always) == .location(.always))
    #expect(lack() == .refresh)
    #expect(lack(nil, .on) == nil && lack(nil, .lowPower) == nil && lack(nil, .restricted) == nil)
    #expect(lack(on: false) == nil && lack(on: false, .allowed) == nil)
}
