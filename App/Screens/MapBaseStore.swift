import Foundation
import SizeUpKit

/// Where the maps' streets come from: the file on the phone when a whole one is there, else today's tiles.
@MainActor enum MapBaseStore {
    /// What fetches and keeps the map files; whoever makes it sets it here. Nil: only today's tiles.
    static var files: MapFiles?
    /// Its base map, as last asked.
    private static var kept: URL?

    /// To be asked at the start and when the files say they changed.
    static func refresh() async { kept = await files?.baseMap() }

    /// Files that drew nothing where they have streets: not used again.
    private static var bad: Set<MapBase> = []

    /// A damaged file goes; the map draws today's tiles.
    static func drop(_ base: MapBase) async {
        bad.insert(base)
        if let kept, base == .file(kept) {
            await files?.dropBase()
            await refresh()
        }
    }

    private static var folder: URL { URL.cachesDirectory.appending(path: "basemap") }
    private static var last: (stamp: String, base: MapBase)?

    /// Asked again each time a map is drawn: a new file is taken up then.
    static func current() -> MapBase {
        // (the kept file is whole, and has a new name for each version)
        if let kept, !bad.contains(.file(kept)) { return .file(kept) }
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
        if let last, last.stamp == stamp { return bad.contains(last.base) ? .internet : last.base }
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
