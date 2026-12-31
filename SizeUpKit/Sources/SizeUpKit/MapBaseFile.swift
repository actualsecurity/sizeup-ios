import Foundation

/// Whether a PMTiles file is whole enough to hand to the map: its header, and every part the header names inside the
/// file. A cut-off or foreign file is left alone, and the map draws today's tiles.
public enum MapBaseFile {
    public static func isWhole(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 127), header.count == 127, let size = try? handle.seekToEnd() else { return false }
        let bytes = [UInt8](header)
        guard bytes[0..<7].elementsEqual("PMTiles".utf8), bytes[7] == 3 else { return false }
        func number(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * $1) } }
        // (the root directory, the metadata, the leaf directories and the tiles: where each starts and how long it is)
        return [8, 24, 40, 56].allSatisfy { at in
            let (end, isTooFar) = number(at).addingReportingOverflow(number(at + 8))
            return !isTooFar && end <= size
        }
    }
}
