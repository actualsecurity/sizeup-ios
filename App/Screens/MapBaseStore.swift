import Foundation
import SizeUpKit

/// Where the maps' streets come from: the file on the phone when a whole one is there, else today's tiles.
@MainActor enum MapBaseStore {
    private static var folder: URL { URL.cachesDirectory.appending(path: "basemap") }
    private static var last: (stamp: String, base: MapBase)?

    /// Asked again each time a map is drawn: a new file is taken up then.
    static func current() -> MapBase {
        var file = folder.appending(path: "base.pmtiles")
        #if DEBUG
        // (the proof with no network reads a file made for it, outside the app)
        let given = ProcessInfo.processInfo.environment["SIZEUP_BASEMAP"].map { URL(filePath: $0) }
        if let given { file = given }
        #endif
        guard let facts = try? FileManager.default.attributesOfItem(atPath: file.path), let size = facts[.size] as? Int,
              let changed = facts[.modificationDate] as? Date else { return .internet }
        // (a name of its own for each file, so that nothing kept of the last one is taken for it)
        let stamp = "\(Int(changed.timeIntervalSince1970 * 1000))-\(size)"
        if let last, last.stamp == stamp { return last.base }
        var base = MapBase.internet
        if MapBaseFile.isWhole(file) {
            let kept = folder.appending(path: "\(stamp).pmtiles")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: kept.path) { try? FileManager.default.copyItem(at: file, to: kept) }
            if FileManager.default.fileExists(atPath: kept.path) { base = .file(kept) }
        }
        last = (stamp, base)
        return base
    }
}
