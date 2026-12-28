import Foundation

/// The words for the codes the API sends ("STRU", "OL"). They are edited in the console's Settings, so the name the hub
/// sends with a code wins. The built-in ones are for a hub that sends none, and a code with no word anywhere is shown as
/// it is: a responder can read a code, never a blank.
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

    /// `sent`: the hub's name for it, where it sends one.
    public func type(_ code: String, _ sent: String? = nil) -> String { Self.said(sent) ?? types[code] ?? code }
    public func subtype(_ code: String, _ sent: String? = nil) -> String { Self.said(sent) ?? subtypes[code] ?? code }
    public func disposition(_ code: String, _ sent: String? = nil) -> String { Self.said(sent) ?? dispositions[code] ?? code }
    public func status(_ code: String, _ sent: String? = nil) -> String { Self.said(sent) ?? statuses[code]?.name ?? code }

    private static func said(_ name: String?) -> String? { name.flatMap { $0.isEmpty ? nil : $0 } }

    /// What a status is for: "free", "dispatched", "enroute", "onscene", "oos", or "" for none. The hub's say where it
    /// gives one; "" from it means none, whatever this version thought of the code.
    func role(_ code: String, _ sent: String?) -> String { sent ?? statuses[code]?.role ?? "" }

    static func progress(role: String) -> UnitOnCall.Progress {
        switch role {
        case "onscene": .onScene
        case "enroute": .responding
        case "dispatched": .dispatched
        case "free": .clear
        default: .other
        }
    }
}
