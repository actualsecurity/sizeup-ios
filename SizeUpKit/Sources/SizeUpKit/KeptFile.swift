import Foundation

/// Something kept in a file of this phone only: not in a backup, and readable while locked once it has been unlocked
/// since it started (iOS wakes the app then).
public struct KeptFile<Value: Codable>: Sendable {
    let url: URL

    public init(_ url: URL) { self.url = url }

    /// Nil: nothing was kept. Throws while it can't be read, before the first unlock: that is not "nothing".
    public func read() throws -> Value? {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    public func write(_ value: Value) throws {
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(value).write(to: url, options: options)
        // (each write makes a new file: said of it again)
        var file = url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    public func remove() { try? FileManager.default.removeItem(at: url) }
}
