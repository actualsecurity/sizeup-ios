import SizeUpKit
import SwiftUI

/// The call's map with the map layers: the nearest pole, milepost or exit written over it, and the Layers button on it.
struct LayeredMap: View {
    let call: SizeUp
    let water: Known<Water>?
    let rigs: [RigMark]
    let firehouses: [Firehouse]
    var people: [RigPerson] = []
    var name: LocalizedStringResource = "Map of the call"
    var photos: [SiteRecord.Photo] = []
    var onPhoto: (String) -> Void = { _ in }
    /// Of the map with what is written over it.
    let height: CGFloat
    @Environment(HubLayers.self) private var hub
    @Environment(LiveHub.self) private var live
    @State private var around = MapLayers.Around.nothing
    @State private var credit = ""
    @AppStorage("map.railroad") private var railroad: Choice = .whenItMatters
    @AppStorage("map.highway") private var highway: Choice = .whenItMatters

    private enum Choice: Int {
        case whenItMatters, on, off
        var chosen: Bool? { self == .whenItMatters ? nil : self == .on }
    }

    var body: some View {
        let shown = Set(MapLayers.Group.allCases.filter { around.isShown($0, chosen: choice($0).wrappedValue.chosen) })
        VStack(alignment: .leading, spacing: 8) {
            ForEach(around.nearest, id: \.self) { near in
                Text(line(near)).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            }
            CallMap(call: call, water: water, rigs: rigs, firehouses: firehouses, people: people.map { live.marked($0) }, photos: photos, onPhoto: onPhoto,
                    layers: around.marks.filter { shown.contains($0.kind.group) }, hasButton: !around.offered.isEmpty, name: name)
                .frame(height: max(100, height - CGFloat(around.nearest.count) * 33)).clipShape(.rect(cornerRadius: 12))
                .overlay(alignment: .topLeading) { if !around.offered.isEmpty { button(shown) } }
        }
        .task(id: Looked(point: call.point, versions: hub.layers.map { $0.version + $0.credit })) { await look() }
    }

    private struct Looked: Equatable {
        let point: Point?
        let versions: [String]
    }

    private func button(_ shown: Set<MapLayers.Group>) -> some View {
        Menu {
            // (the credit the data asks for, over what it is about)
            SwiftUI.Section(([credit] + around.credits).joined(separator: "\n")) {
                ForEach(around.offered, id: \.self) { group in
                    Toggle(group == .highway ? "Highway exits and mileposts"
                           : around.marks.contains { $0.kind == .pole } ? "Railroad poles, mileposts and tracks" : "Railroad mileposts and tracks",
                           isOn: Binding(get: { shown.contains(group) }, set: { choice(group).wrappedValue = $0 ? .on : .off }))
                }
            }
        } label: {
            Image(systemName: "square.3.layers.3d").font(.title2).frame(width: 48, height: 48)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
        }
        .tint(.primary)
        .accessibilityLabel("Layers")
        .padding(8)
    }

    private func choice(_ group: MapLayers.Group) -> Binding<Choice> { group == .railroad ? $railroad : $highway }

    /// Never a guess about which track, nor which direction.
    private func line(_ near: MapLayers.Nearest) -> String {
        let far = Measurement(value: near.metres, unit: UnitLength.meters).formatted(.measurement(width: .abbreviated, usage: .road))
        return String(localized: "\(near.mark.title) · \(far) away")
    }

    /// Off the main thread, both the reading and the looking.
    private func look() async {
        guard let point = call.point, let layers = await Self.layers.value else { return }
        let theirs = hub.layers
        let found = await Task.detached(priority: .userInitiated) { layers.around(point, hub: theirs) }.value
        guard !Task.isCancelled else { return }
        around = found
        credit = String(localized: "Data © OpenStreetMap contributors (ODbL), \(layers.date)")
    }

    private static var layers: Task<MapLayers?, Never> {
        #if DEBUG
        // (screen tests draw invented ones)
        if let file = ProcessInfo.processInfo.environment["SIZEUP_LAYERS"] {
            return Task.detached { (try? Data(contentsOf: URL(filePath: file))).flatMap { try? MapLayers(data: $0) } }
        }
        #endif
        return MapLayers.builtIn
    }
}
