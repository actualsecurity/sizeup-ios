import Foundation

/// Whether a PMTiles file is whole enough to hand to the map: its header, and every part the header names inside the
/// file. A cut-off or foreign file is left alone, and the map draws today's tiles.
public enum MapBaseFile {
    /// Whether the file says it has streets for this place at this zoom: then a map with none there is a damaged file.
    public static func covers(_ file: URL, _ point: Point, zoom: Double) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 127), header.count == 127 else { return false }
        let bytes = [UInt8](header)
        func degrees(_ at: Int) -> Double { Double(Int32(bitPattern: (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) })) / 10_000_000 }
        // (the least zoom, then west, south, east, north)
        return zoom >= Double(bytes[100]) && (degrees(102)...max(degrees(102), degrees(110))).contains(point.longitude)
            && (degrees(106)...max(degrees(106), degrees(114))).contains(point.latitude)
    }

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
