import Foundation

/// The words for the codes the API sends ("STRU", "OL"). A code this version of the app has no word for is shown as it is:
/// a responder can read a code, never a blank.
public struct Names: Decodable, Sendable {
    struct Status: Decodable, Sendable { let name, role: String }

    let types, subtypes, dispositions: [String: String]
    let statuses: [String: Status]

    public static let bundled: Names = {
        guard let url = Bundle.module.url(forResource: "names", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let names = try? JSONDecoder().decode(Names.self, from: data)
        else { return Names(types: [:], subtypes: [:], dispositions: [:], statuses: [:]) }
        return names
    }()

    public func type(_ code: String) -> String { types[code] ?? code }
    public func subtype(_ code: String) -> String { subtypes[code] ?? code }
    public func disposition(_ code: String) -> String { dispositions[code] ?? code }
    public func status(_ code: String) -> String { statuses[code]?.name ?? code }

    func isOutOfService(_ code: String) -> Bool { statuses[code]?.role == "oos" }

    func progress(_ code: String) -> UnitOnCall.Progress {
        switch statuses[code]?.role {
        case "onscene": .onScene
        case "enroute": .responding
        case "dispatched": .dispatched
        case "free": .clear
        default: .other
        }
    }
}
