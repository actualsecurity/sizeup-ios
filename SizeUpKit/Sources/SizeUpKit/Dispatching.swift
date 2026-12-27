import Foundation

/// Who is dispatching the department, as the hub says it. Nil wherever the hub doesn't say, and for a mode this
/// version doesn't know: the app never assumes either one.
public struct Dispatching: Hashable, Sendable {
    public enum Who: String, Sendable {
        case sixtyControl = "60control"
        case pcfd
    }

    public let who: Who
    /// The hub's words: "PCFD is dispatching".
    public let words: String
    /// Since the last switch; nil when the hub has no record of one.
    public let since: Date?

    public init?(mode: String, label: String, since: TimeInterval?) {
        guard let who = Who(rawValue: mode), !label.isEmpty else { return nil }
        (self.who, words) = (who, label)
        self.since = since.map(Date.init(timeIntervalSince1970:))
    }
}
