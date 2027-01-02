import SizeUpKit
import SwiftUI

/// Which rig, for a driver or an officer: one page, one tap. "To station" is said already: a rig adds to it, and its
/// firehouse goes with it. Closing leaves "To station" as it is.
///
/// Taking none, the same page asks which station (#126): the company's on top, one tap. With no rig to offer, it opens
/// on the stations.
struct RigChoiceScreen: View {
    let call: SizeUp.ID
    @Environment(Crew.self) private var crew
    @Environment(OwnProfile.self) private var own
    @Environment(RigStars.self) private var stars
    @Environment(\.dismiss) private var dismiss
    /// The huge rig's code, growing with the person's text size.
    @ScaledMetric(relativeTo: .largeTitle) private var hugeCode = 68

    /// What the order goes by, as it was when the page opened: what is learned later moves nothing under a finger.
    private struct Opened {
        let primary, duty, home: String?
        let stars: Set<String>?
    }
    @State private var opened: Opened?
    /// The buttons have just moved: a tap already on its way doesn't count (as with the answers).
    @State private var isSettling = true
    @State private var moves = 0
    /// A finger is on a button: it stays deaf until that is lifted.
    @State private var isTouching = false
    /// The button whose tap did nothing: it says so.
    @State private var refused = Refusals()
    /// Closed at every opening of the page.
    @State private var isOthersOpen = false
    /// Taking no rig: the page shows the stations.
    @State private var isStations = false
    /// The tallest the "Updating" bar has been. It only grows: the bar's going moves nothing.
    @State private var barRoom: CGFloat = 0
    /// What the buttons' places are measured in: scrolling moves nothing there.
    private static let content = "rigs"

    private var choice: RigChoice? { crew.coming[call]?.rigChoice }

    private var page: RigPage? {
        guard let choice, let opened else { return nil }
        return RigPage(choice, primary: opened.primary, stars: opened.stars, duty: opened.duty, home: opened.home)
    }

    var body: some View {
        let page = page, picked = crew.getting(call)?.rig
        NavigationStack {
            VStack(spacing: 0) {
                Banners(call: call, isUpdatingElsewhere: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if isStations {
                            stations
                        } else if let page {
                            if page.isEmpty { Text("None of your rigs is free").font(.headline) }
                            if page.kind == .company { Text("You'll ride as crew").font(.subheadline).foregroundStyle(.quiet) }
                            ForEach(page.groups) { group(of: $0, title: page.heading($0), on: page, picked: picked) }
                            if !page.others.isEmpty {
                                if !page.isOthersOnly { othersRow(page) }
                                if isOthersOpen || page.isOthersOnly {
                                    ForEach(page.others) { group(of: $0, title: $0.firehouse?.name ?? String(localized: "No station set"), on: page, picked: picked) }
                                }
                            }
                        }
                        if !isStations, picked != nil || choice?.firehouses.isEmpty == false {
                            Button { if takes("none") { takeNone() } } label: { Text("Not taking a rig").font(.headline).frame(maxWidth: .infinity, minHeight: 60).contentShape(.rect) }
                                .buttonStyle(touched("none"))
                                .modifier(Watched(in: Self.content, moved: settle, gone: { touch(false) }))
                                .disabled(isOff)
                                .modifier(refusal("none"))
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .padding(.bottom, barRoom)
                    .coordinateSpace(.named(Self.content))
                }
                // (it takes no tap, and the end of the page can be scrolled clear of it)
                .overlay(alignment: .bottom) {
                    StaleBanner(call: call, part: .updating, measured: { barRoom = max(barRoom, $0) }).allowsHitTesting(false)
                }
                // (the stations start at the top, however far down the rigs were left)
                .id(isStations)
                // (a banner over them, or the phone turned: they all move together)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { old, new in if differ(old, new) { settle() } }
            }
            .navigationTitle(isStations ? "Which station?" : "Which rig?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .onAppear {
            guard opened == nil else { return }
            let profile = own.profile
            opened = Opened(primary: profile?.member.unit, duty: crew.knownDuty?.place?.id, home: profile?.homeFirehouse, stars: stars.stars)
            isStations = choice.map { $0.rigs.isEmpty && $0.others.isEmpty && !$0.firehouses.isEmpty } == true && crew.getting(call)?.rig == nil
            settle()
        }
        // (one went out of service or came back; where the others stay put, too)
        .onChange(of: page.map { ($0.groups + $0.others).map { $0.tiles.map(\.id) } }) { old, _ in if old != nil { settle() } }
        .onChange(of: choice?.firehouses.map(\.id)) { old, _ in if old != nil, isStations { settle() } }
        // (the picked one is in there, or nothing is on top)
        .onChange(of: page?.opensOthers(picked: picked) == true) { _, opens in if opens { isOthersOpen = true } }
        .onChange(of: isSettling) { _, isSettling in if isSettling { refused.buttonsMoved() } }
        .task(id: moves) {
            try? await Task.sleep(for: SizeUpScreen.settling)
            while isTouching, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            if !Task.isCancelled { isSettling = false }
        }
        // (the call closed, the person said something else on another phone, or there is nothing left to pick or undo)
        .onChange(of: isOver) { if isOver { dismiss() } }
    }

    private var isOver: Bool {
        guard let choice, crew.mine(call) == .toStation else { return true }
        return choice.rigs.isEmpty && choice.others.isEmpty && choice.firehouses.isEmpty && crew.getting(call)?.rig == nil
    }

    private func settle() { (isSettling, moves) = (true, moves + 1) }

    private func touch(_ isDown: Bool) { isTouching = isDown }

    /// Deaf, for one no finger is on.
    private var isOff: Bool { isSettling && !isTouching }

    private func refusal(_ key: String, _ words: String = String(localized: "Not sent. Tap again")) -> Refusal {
        Refusal(key: key, words: words, isOff: isOff, refused: $refused) { touch(false) }
    }

    private func touched(_ key: String) -> Touched {
        Touched { isDown in
            refused.press(key, isDown: isDown)
            touch(isDown)
        }
    }

    /// Whether a tap may do what its button says. A finger that was down while it moved is refused here too (#132).
    private func takes(_ key: String) -> Bool {
        refused.takes(key, isSettling: isSettling)
    }

    /// Nil: "To station", with no rig and no firehouse.
    private func say(_ getting: Statement.Getting?) {
        if crew.getting(call) != getting { crew.say(.answer(.toStation, call: call, getting: getting)) }
        dismiss()
    }

    /// A rig picked before is dropped at once: closing the stations can't keep it. With no station to ask about, that
    /// is all, and the page closes.
    private func takeNone() {
        guard choice?.firehouses.isEmpty == false else { return say(nil) }
        if crew.getting(call)?.rig != nil { crew.say(.answer(.toStation, call: call)) }
        isStations = true
        settle()                                                  // (a second tap of a double one lands on nothing)
    }

    @ViewBuilder private var stations: some View {
        if let choice, let opened {
            let (own, others) = choice.stations(home: opened.home)
            let picked = crew.getting(call).flatMap { $0.rig == nil ? $0.place : nil }
            if let own { station(own, isOwn: true, isPicked: picked == own.id) }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(Array(stride(from: 0, to: others.count, by: 2)), id: \.self) { first in
                    GridRow {
                        station(others[first], isOwn: false, isPicked: picked == others[first].id)
                        if first + 1 < others.count {
                            station(others[first + 1], isOwn: false, isPicked: picked == others[first + 1].id)
                        } else {
                            Color.clear.gridCellUnsizedAxes(.vertical)
                        }
                    }
                }
            }
        }
    }

    /// One tap says it and closes the page.
    private func station(_ place: Place, isOwn: Bool, isPicked: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        let key = "station \(place.id)"
        return Button { if takes(key) { say(.init(place: place.id)) } } label: {
            VStack(spacing: 2) {
                Text(place.name).font(isOwn ? .title.weight(.heavy) : .title3.bold()).multilineTextAlignment(.center)
                if isOwn { Text("Your company").font(.subheadline.bold()) }
            }
            .padding(.horizontal, 8).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: isOwn ? 96 : 84, maxHeight: isOwn ? nil : .infinity)
            .background(isOwn ? Color.mine : Color(uiColor: .secondarySystemBackground), in: shape)
            .overlay(alignment: .topLeading) { if isPicked { Image(systemName: "checkmark.circle.fill").padding(7) } }
            .overlay { if isPicked { shape.strokeBorder(Color.primary, lineWidth: 4) } }
            .foregroundStyle(isOwn ? .white : .primary)
            .contentShape(.rect)
        }
        .buttonStyle(touched(key))
        .modifier(Watched(in: Self.content, moved: settle, gone: { touch(false) }))
        .accessibilityLabel(isOwn ? "\(place.name), your company's station" : place.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .disabled(isOff)
        .modifier(refusal(key))
    }

    /// Opens in place: nothing over it moves.
    private func othersRow(_ page: RigPage) -> some View {
        Button {
            guard takes("others") else { return }
            isOthersOpen.toggle()
        } label: {
            HStack(spacing: 8) {
                Text("Other rigs").font(.headline)
                if page.kind == .driver { Text("as crew").font(.subheadline).foregroundStyle(.quiet) }
                Spacer()
                Image(systemName: isOthersOpen ? "chevron.down" : "chevron.right").accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 60)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }
        .buttonStyle(touched("others"))
        .modifier(Watched(in: Self.content, moved: settle, gone: { touch(false) }))
        .accessibilityValue(isOthersOpen ? "open" : "closed")
        .disabled(isOff)
        .modifier(refusal("others", String(localized: "Tap again")))
    }

    @ViewBuilder private func group(of group: RigPage.Group, title: String, on page: RigPage, picked: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).foregroundStyle(.quiet)
                .accessibilityAddTraits(.isHeader)
            ForEach(group.tiles.filter(\.isHighlighted)) { tile($0, in: group, on: page, picked: picked) }
            Columns(spacing: 8) {
                ForEach(group.tiles.filter { !$0.isHighlighted }) { tile($0, in: group, on: page, picked: picked) }
            }
        }
    }

    private func tile(_ tile: RigPage.Tile, in group: RigPage.Group, on page: RigPage, picked: String?) -> some View {
        let rig = tile.rig, isPicked = picked == rig.id, isLarge = tile.isHighlighted
        // (still to be had: a driver and an officer ride together)
        let holding = crew.coming[call].map { page.holding(rig.id, in: $0) }
        // (who has it on a line of its own, by first name: a long one cuts nothing of the rig's state, #132)
        let state = [rig.isDue ? String(localized: "Dispatched") : nil, rig.isSpare ? String(localized: "Spare") : nil].compactMap(\.self)
        let mainly = page.kind == .company ? String(localized: "Main rig") : String(localized: "Your rig")
        let spoken = [rig.name, rig.title, tile.isPrimary ? mainly : "", isLarge ? String(localized: "highlighted") : ""]
            + [rig.isDue ? String(localized: "Dispatched") : "", rig.isSpare ? String(localized: "Spare") : ""]
            + (holding?.spoken ?? [])
        let shape = RoundedRectangle(cornerRadius: tile.isHuge ? 18 : 14)
        let check = Image(systemName: "checkmark.circle.fill"), star = Image(systemName: "star.fill")
        return Button { if takes(rig.id) { say(page.getting(tile, in: group)) } } label: {
            VStack(spacing: tile.isHuge ? 0 : 2) {
                if tile.isHuge {
                    HStack(spacing: 6) {
                        star
                        if tile.isPrimary { Text(mainly) }
                    }
                    .font(.title3.bold())
                    Text(rig.name).font(.system(size: hugeCode, weight: .heavy)).lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        if isLarge { star.font(.title3) }
                        Text(rig.name).font(isLarge ? .largeTitle.weight(.heavy) : .title.bold()).lineLimit(1)
                    }
                }
                // Both lines always have their room, as wide as "Dispatched" at the least: what is learned while the page
                // is open changes no tile's size.
                Group {
                    line {
                        if let name = holding?.name {
                            Label(name, systemImage: "person.fill").labelStyle(Marked())
                        } else {
                            Text(holding?.words ?? "")
                        }
                    }
                    line { Text(state.joined(separator: " · ")) }
                }
                .font(tile.isHuge ? .title3.bold() : .footnote.bold())
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            // (a tile in a row is as tall as its tallest neighbour)
            .frame(maxWidth: .infinity, minHeight: tile.isHuge ? 156 : isLarge ? 96 : 84, maxHeight: isLarge ? nil : .infinity)
            .background(isLarge ? Color.mine : Color(uiColor: .secondarySystemBackground), in: shape)
            // (in the corner: it takes no room from the code)
            .overlay(alignment: .topLeading) { if isPicked { check.font(.body).padding(7) } }
            .overlay { if isPicked { shape.strokeBorder(Color.primary, lineWidth: 4) } }
            .foregroundStyle(isLarge ? .white : .primary)
            .contentShape(.rect)
        }
        .buttonStyle(touched(rig.id))
        .modifier(Watched(in: Self.content, moved: settle, gone: { touch(false) }))
        .accessibilityLabel(spoken.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
        .disabled(isOff)
        .modifier(refusal(rig.id))
    }
}

/// One line of a tile, there whether or not it has words.
private func line(@ViewBuilder _ words: () -> some View) -> some View {
    Text("Dispatched").lineLimit(1).hidden()
        .frame(maxWidth: .infinity)
        // (a little smaller before any of it is cut)
        .overlay { words().lineLimit(1).minimumScaleFactor(0.8).truncationMode(.tail) }
}

/// A person's mark close by their name.
private struct Marked: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

/// Says when a button is no longer where it was, as `SizeUpScreen` does for the answers.
private struct Watched: ViewModifier {
    let space: String
    let moved: () -> Void
    /// Made anew under a finger, a button never says it was lifted.
    let gone: () -> Void

    init(in space: String, moved: @escaping () -> Void, gone: @escaping () -> Void) { (self.space, self.moved, self.gone) = (space, moved, gone) }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { old, new in if differ(old, new) { moved() } }
            .onDisappear(perform: gone)
    }
}

/// More than rounding.
private func differ(_ a: CGRect, _ b: CGRect) -> Bool {
    max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height)) > 1
}

/// Three across, two or one where the codes need the room at this text size. No tile's width goes by words that change.
private struct Columns: Layout {
    let spacing: CGFloat

    private func count(_ tiles: Subviews, in width: CGFloat) -> Int {
        let widest = tiles.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return [3, 2].first { widest <= (width - spacing * CGFloat($0 - 1)) / CGFloat($0) } ?? 1
    }

    private func rows(_ tiles: Subviews, in width: CGFloat) -> (column: CGFloat, count: Int, heights: [CGFloat]) {
        let count = count(tiles, in: width), column = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
        let heights = stride(from: 0, to: tiles.count, by: count).map { start in
            tiles[start..<min(start + count, tiles.count)].map { $0.sizeThatFits(.init(width: column, height: nil)).height }.max() ?? 0
        }
        return (column, count, heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width, heights = rows(subviews, in: width).heights
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(heights.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (column, count, heights) = rows(subviews, in: bounds.width)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            for (at, tile) in subviews.dropFirst(row * count).prefix(count).enumerated() {
                tile.place(at: CGPoint(x: bounds.minX + CGFloat(at) * (column + spacing), y: y), proposal: .init(width: column, height: height))
            }
            y += height + spacing
        }
    }
}
