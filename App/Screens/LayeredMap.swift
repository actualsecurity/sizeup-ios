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
    @Environment(\.scenePhase) private var phase
    @State private var outlines: MapOutlines?
    @State private var filesChanged = 0
    @State private var around = MapLayers.Around.nothing
    @State private var credit = ""
    @State private var zoom: Double?
    /// What was switched, for the call it was switched on: every new call starts at the defaults.
    @AppStorage("map.callLayers") private var stored = ""

    private var choices: MapLayerChoices { MapLayerChoices(stored: stored, call: call.id) }

    /// Why there is nothing of a row here; nil when it can show.
    private func lack(_ row: MapLayerGroup.Row) -> String? {
        switch row.source {
        case .builtIn(let group): around.offered.contains(group) ? nil : String(localized: "None near")
        case .aerial: nil
        case .call:
            switch row.id {
            case "hydrants":
                switch water {
                case .known(let water): water.usable.isEmpty && water.unusable.isEmpty ? String(localized: "None near") : nil
                case .unread: String(localized: "Hydrants not available")
                case .notKnown: String(localized: "Not available yet")
                case nil: String(localized: "Loading")
                }
            case "points": call.facts.values.contains { $0.contains { $0.point != nil } } ? nil : String(localized: "None on this call")
            case "rigs": rigs.isEmpty ? String(localized: "None on this call") : nil
            case "closures": data.objects.roads != nil ? nil : lackOfClosures
            default: String(localized: "Not available yet")
            }
        }
    }

    /// As on the Map page.
    private var lackOfClosures: String {
        if data.objects.isRoadsUnread || data.isUnanswered { return String(localized: "Road closures not available") }
        let features = data.features ?? [:]
        return features.isEmpty || features["map_objects"] == true ? String(localized: "Loading") : String(localized: "Not available yet")
    }

    /// What must be read with the closures: that they are missing or the list may be short, and how old it is.
    private func closureNote(_ roads: MapRoads.Shown?) -> String? {
        guard let roads else { return data.objects.isRoadsUnread ? String(localized: "Road closures not available") : nil }
        let words = [roads.warning, roads.age].compactMap(\.self)
        return words.isEmpty ? nil : words.joined(separator: ". ")
    }

    /// Every row, whether it can show or not.
    private var offered: [MapLayerGroup] {
        MapLayerGroup.all.map { group in
            MapLayerGroup(id: group.id, title: group.title, rows: group.rows.filter { $0.source != .aerial || MapStyle.aerial != nil })
        }
    }

    /// The zoom from which a row shows.
    private static func from(_ row: MapLayerGroup.Row) -> Double {
        let zooms = MapLookFile.shared.zooms
        return switch row.id {
        case "points": zooms.callPoints
        case "railroad": zooms.mileposts
        case "highway": zooms.exits
        default: 0
        }
    }

    private func isOn(_ row: MapLayerGroup.Row) -> Bool {
        let matters = if case .builtIn(let group) = row.source { around.mattering.contains(group) } else { false }
        return choices.isOn(row, matters: matters)
    }

    var body: some View {
        let offered = offered
        let rows = offered.flatMap(\.rows).filter { lack($0) == nil }
        let shown = Set(rows.compactMap { row -> MapLayers.Group? in if case .builtIn(let group) = row.source, isOn(row) { group } else { nil } })
        let hidden = Set(rows.filter { !isOn($0) }.map(\.id))
        let isClosuresOn = offered.flatMap(\.rows).contains { $0.id == "closures" && isOn($0) }
        let roads = isClosuresOn ? data.objects.roadsShown : nil
        let note = isClosuresOn ? closureNote(roads) : nil
        VStack(alignment: .leading, spacing: 8) {
            ForEach(around.nearest, id: \.self) { near in
                Text(line(near)).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let note {
                Label(note, systemImage: "exclamationmark.triangle.fill").font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            CallMap(call: call, water: water, outlines: outlines, rigs: rigs, units: live.units, people: people.map { live.marked($0) }, photos: photos, onPhoto: onPhoto,
                    layers: around.marks.filter { shown.contains($0.kind.group) }, hidden: hidden,
                    closures: roads?.drawn.map { MapClosure($0, until: $0.until.map { String(localized: "Until \($0.dayAndClock)") }, age: roads?.age) } ?? [],
                    hasButton: true, name: name,
                    onZoom: { new in Task { zoom = new } })
                .frame(height: max(100, height - CGFloat(around.nearest.count + (note == nil ? 0 : 1)) * 33)).clipShape(.rect(cornerRadius: 12))
                .overlay(alignment: .topLeading) { button(offered) }
        }
        .task(id: phase == .active) { if phase == .active { await data.followClosures() } }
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
        .menuOrder(.fixed)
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
        let from = Self.from(row)
        return MapLayerToggle(name: name, isOn: isShown, missing: lack(row), isZoomedOut: isOn(row) && (zoom ?? from) < from)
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
