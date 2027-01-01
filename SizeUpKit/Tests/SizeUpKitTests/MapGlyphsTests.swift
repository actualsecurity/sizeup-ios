import Foundation
import Testing
@testable import SizeUpKit

/// The website's copy of the shapes is the app's own. `Tools/map-icons.sh` writes it.
@Test func theSvgOfTheMapsShapesIsMadeFromTheOnesTheAppDraws() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../App/Resources/map-icons/map-icons.svg").standardized
    if ProcessInfo.processInfo.environment["WRITE_MAP_ICONS"] != nil {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try MapGlyph.svg.write(to: file, atomically: true, encoding: .utf8)
    }
    #expect(try String(contentsOf: file, encoding: .utf8) == MapGlyph.svg, "run Tools/map-icons.sh")
    #expect(Set(MapGlyph.all.map(\.name)).count == MapGlyph.all.count)
}
