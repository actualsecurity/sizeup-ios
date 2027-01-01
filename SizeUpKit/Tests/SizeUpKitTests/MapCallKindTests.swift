import Testing
@testable import SizeUpKit

@Test func aCallsSignGoesByItsTypeAndWhatIsSaidUnderIt() {
    let cases: [(String, String, MapCallKind)] = [
        ("Structure fire", "Residential", .fire), ("Motor vehicle fire", "Car", .fire), ("BLS", "", .ems), ("MVA", "Injuries", .vehicle),
        ("Rescue", "Water", .rescue), ("Alarm", "Commercial", .alarm), ("Alarm", "Atmospheric gas alarm", .gas), ("Hazard", "Gas leak", .gas),
        ("Hazard", "Wires", .wires), ("Service", "Water", .water), ("Service", "Lift", .other), ("Something new", "", .other),
    ]
    for (kind, detail, sign) in cases { #expect(MapCallKind(kind: kind, detail: detail) == sign, "\(kind) \(detail)") }
}
