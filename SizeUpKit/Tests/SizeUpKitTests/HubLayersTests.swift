import Foundation
import Testing
@testable import SizeUpKit

private actor Hub: LayerHub {
    var listed: [HubLayer.Listing] = []
    var fails: HubFailure?
    private(set) var reads: [String] = []

    func set(_ listed: [(String, String)], fails: HubFailure? = nil) {
        (self.listed, self.fails) = (listed.map { HubLayer.Listing(key: $0.0, version: $0.1, credit: "Example") }, fails)
    }

    func layers() async throws(HubFailure) -> [HubLayer.Listing] {
        if let fails { throw fails }
        return listed
    }

    func layer(_ key: String) async throws(HubFailure) -> (version: String, spots: [HubLayer.Spot]) {
        reads.append(key)
        return (listed.first { $0.key == key }!.version, [.init(latitude: 41.5, longitude: -73.5, kind: "pole", label: "1")])
    }
}

@MainActor @Test func theHubsLayersAreReadOnceForEachVersionKeptAndRemovedAtSignOut() async {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let hub = Hub(), layers = HubLayers(hub: hub, folder: folder)
    await hub.set([("rail-poles", "a"), ("something-new", "a")])
    #expect(await layers.read())
    #expect(await layers.read())
    #expect(await hub.reads == ["rail-poles"])
    await hub.set([("rail-poles", "b")])
    await layers.read()
    #expect(layers.layers.map(\.version) == ["b"])
    // (no longer listed, or not reached: the copy stays)
    await hub.set([])
    await layers.read()
    await hub.set([], fails: .unreachable)
    #expect(await layers.read() == false)
    await hub.set([], fails: .notServed)
    #expect(await layers.read())
    let again = HubLayers(hub: nil, folder: folder)
    again.load()
    #expect(again.layers == layers.layers)
    layers.forget()
    #expect(layers.layers.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
}
