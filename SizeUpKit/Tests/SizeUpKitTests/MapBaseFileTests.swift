import Foundation
import Testing
@testable import SizeUpKit

/// A made-up header whose four parts lie one after the other, and the parts.
private func archive(cutBy: Int = 0, magic: String = "PMTiles", version: UInt8 = 3) -> Data {
    var data = Data(magic.utf8) + [version]
    for part in 0..<4 {
        for number in [UInt64(127 + part * 10), 10] { data += (0..<8).map { UInt8(number >> (8 * $0) & 255) } }
    }
    data += Data(count: 127 - data.count + 40)
    return data.dropLast(cutBy)
}

struct MapBaseFileTests {
    private func isWhole(_ data: Data) throws -> Bool {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pmtiles")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return MapBaseFile.isWhole(file)
    }

    @Test func onlyAWholeArchiveIsUsed() throws {
        #expect(try isWhole(archive()))
        #expect(try !isWhole(archive(cutBy: 1)))
        #expect(try !isWhole(archive(magic: "NotTile")))
        #expect(try !isWhole(archive(version: 2)))
        #expect(try !isWhole(Data("PMTiles".utf8)))
        #expect(!MapBaseFile.isWhole(URL(filePath: "/nowhere.pmtiles")))
    }
}
