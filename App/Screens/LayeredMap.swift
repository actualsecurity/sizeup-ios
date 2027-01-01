import SizeUpKit
import SwiftUI

/// The call's map with the map layers: the nearest pole, milepost or exit written over it, and the Layers button on it.
struct LayeredMap: View {
    let call: SizeUp
    let water: Known<Water>?
    let rigs: [RigMark]
    var people: [RigPerson] = []
    var name: LocalizedStringResource = "Map of the call"
    /// The outlines the hub says are the call's building: lit on the map. None: the pin alone.
    var buildings: [String] = []
    var photos: [SiteRecord.Photo] = []
    var onPhoto: (String) -> Void = { _ in }
    /// Of the map with what is written over it.
    let height: CGFloat
    @Environment(HubLayers.self) private var hub
    @Environment(LiveHub.self) private var live
    @Environment(MapData.self) private var data
    @State private var outlines: MapOutlines?
    @State private var filesChanged = 0
    @State private var around = MapLayers.Around.nothing
    @State private var credit = ""
    /// What was switched, for the call it was switched on: every new call starts at the defaults.
    @AppStorage("map.callLayers") private var stored = ""

    private var choices: MapLayerChoices { MapLayerChoices(stored: stored, call: call.id) }

    /// Only what there is something of is in the list.
    private var offered: [MapLayerGroup] {
        MapLayerGroup.all.compactMap { group in
            let rows = group.rows.filter { row in
                switch row.source {
                case .builtIn(let group): around.offered.contains(group)
                case .aerial: MapStyle.aerial != nil
                case .call:
                    switch row.id {
                    case "hydrants": if case .known(let water) = water { !water.usable.isEmpty || !water.unusable.isEmpty } else { false }
                    case "points": call.facts.values.contains { $0.contains { $0.point != nil } }
                    case "rigs": !rigs.isEmpty
                    default: false
                    }
                }
            }
            return rows.isEmpty ? nil : MapLayerGroup(id: group.id, title: group.title, rows: rows)
        }
    }

    private func isOn(_ row: MapLayerGroup.Row) -> Bool {
        let matters = if case .builtIn(let group) = row.source { around.mattering.contains(group) } else { false }
        return choices.isOn(row, matters: matters)
    }

    var body: some View {
        let offered = offered
        let rows = offered.flatMap(\.rows)
        let shown = Set(rows.compactMap { row -> MapLayers.Group? in if case .builtIn(let group) = row.source, isOn(row) { group } else { nil } })
        let hidden = Set(rows.filter { !isOn($0) }.map(\.id))
        VStack(alignment: .leading, spacing: 8) {
            ForEach(around.nearest, id: \.self) { near in
                Text(line(near)).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            }
            CallMap(call: call, water: water, outlines: outlines, rigs: rigs, units: live.units, people: people.map { live.marked($0) }, photos: photos, onPhoto: onPhoto,
                    layers: around.marks.filter { shown.contains($0.kind.group) }, hidden: hidden, hasButton: !offered.isEmpty, name: name)
                .frame(height: max(100, height - CGFloat(around.nearest.count) * 33)).clipShape(.rect(cornerRadius: 12))
                .overlay(alignment: .topLeading) { if !offered.isEmpty { button(offered) } }
        }
        .task(id: Looked(point: call.point, versions: hub.layers.map { $0.version + $0.credit })) { await look() }
        .onReceive(NotificationCenter.default.publisher(for: .mapDataChanged).receive(on: DispatchQueue.main)) { _ in filesChanged += 1 }
        .task(id: Outlined(point: call.point, lit: buildings, isOn: data.features?["map_outlines"], files: filesChanged)) {
            let found = await data.outlines(in: call.point.map { MapArea(around: $0) }, zoom: 18, lit: buildings)
            if !Task.isCancelled { outlines = found }
            // (what isn't on the phone yet; it says so when it has come, and this runs again)
            if let point = call.point { await data.fetchOutlines(around: point) }
        }
    }

    private struct Looked: Equatable {
        let point: Point?
        let versions: [String]
    }

    private struct Outlined: Equatable {
        let point: Point?
        let lit: [String]
        let isOn: Bool?
        let files: Int
    }

    private func button(_ groups: [MapLayerGroup]) -> some View {
        Menu {
            ForEach(groups) { group in section(group) }
        } label: {
            Image(systemName: "square.3.layers.3d").font(.title2).frame(width: 48, height: 48)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
        }
        .tint(.primary)
        .accessibilityLabel("Layers")
        .padding(8)
    }

    // (in pieces: as one expression the compiler gave up on it on a slower Mac)
    private func section(_ group: MapLayerGroup) -> some View {
        // (the credit the data asks for, over what it is about)
        var lines = [group.title]
        if group.id == "around" { lines += [credit] + around.credits }
        let title: String = lines.filter { !$0.isEmpty }.joined(separator: "\n")
        return SwiftUI.Section(title) {
            ForEach(group.rows) { row in toggle(row) }
        }
    }

    private func toggle(_ row: MapLayerGroup.Row) -> some View {
        var name: String = row.name
        if row.id == "railroad", around.marks.contains(where: { $0.kind == .pole }) { name = String(localized: "Railroad poles, mileposts and tracks") }
        let isShown = Binding<Bool>(get: { isOn(row) }, set: { on in
            var chosen = choices
            chosen.set(row.id, on)
            stored = chosen.stored(in: stored, call: call.id)
        })
        return Toggle(name, isOn: isShown)
    }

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
