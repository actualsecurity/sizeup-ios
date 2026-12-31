/// Which sign a call gets on the maps: by the words for its type and what is said under it.
public enum MapCallKind: String, CaseIterable, Sendable {
    case fire, ems, alarm, gas, water, wires, vehicle, rescue, other

    /// `kind` and `detail` as the screens write them: "Structure fire", "Gas leak".
    public init(kind: String, detail: String = "") {
        let kind = kind.lowercased(), detail = detail.lowercased()
        let says = { (words: [String]) in words.contains { detail.contains($0) } }
        self = switch kind {
        case let fire where fire.hasSuffix("fire"): .fire
        case "als", "bls", "ems": .ems
        case "mva": .vehicle
        case "rescue": .rescue
        // (the detail says what an alarm or a hazard is about)
        case _ where says(["gas", "hazmat", "fuel"]): .gas
        case _ where says(["wires", "transformer", "electrical"]): .wires
        case "alarm": .alarm
        case _ where says(["water"]): .water
        default: .other
        }
    }
}
