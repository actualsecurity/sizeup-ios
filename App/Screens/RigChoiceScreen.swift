import SizeUpKit
import SwiftUI

/// Which rig, for a driver or an officer: one page, one tap. "To station" is said already: a rig adds to it, and its
/// firehouse goes with it. Closing leaves "To station" as it is.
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

    private var choice: RigChoice? { crew.coming[call]?.rigChoice }

    private var page: RigPage? {
        guard let choice, let opened else { return nil }
        return RigPage(choice, primary: opened.primary, stars: opened.stars, duty: opened.duty, home: opened.home)
    }

    var body: some View {
        let page = page, picked = crew.getting(call)?.rig
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let page {
                        if page.isEmpty { Text("None of your rigs is free").font(.headline) }
                        ForEach(page.groups) { group(of: $0, on: page, picked: picked) }
                    }
                    if picked != nil {
                        Button { say(nil) } label: { Text("Not taking a rig").font(.headline).frame(maxWidth: .infinity, minHeight: 60).contentShape(.rect) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .disabled(isSettling)
            }
            // (a banner over the page pushes all of it down; scrolling is the person's own doing)
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { old, new in if abs(new - old) > 8 { settle() } }
            .safeAreaInset(edge: .top, spacing: 0) { Banners(call: call) }
            .navigationTitle("Which rig?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .onAppear {
            guard opened == nil else { return }
            let profile = own.profile
            opened = Opened(primary: profile?.member.unit, duty: crew.knownDuty?.place?.id, home: profile?.homeFirehouse, stars: stars.stars)
            settle()
        }
        // (one was taken, went out of service, or came back)
        .onChange(of: page?.groups.map { $0.tiles.map(\.id) }) { old, _ in if old != nil { settle() } }
        .task(id: moves) {
            try? await Task.sleep(for: SizeUpScreen.settling)
            if !Task.isCancelled { isSettling = false }
        }
        // (the call closed, the person said something else on another phone, or there is nothing left to pick or undo)
        .onChange(of: isOver) { if isOver { dismiss() } }
    }

    private var isOver: Bool {
        guard let choice, crew.mine(call) == .toStation else { return true }
        return choice.rigs.isEmpty && crew.getting(call)?.rig == nil
    }

    private func settle() { (isSettling, moves) = (true, moves + 1) }

    /// Nil: "To station", with no rig and no firehouse.
    private func say(_ getting: Statement.Getting?) {
        guard !isSettling else { return }
        if crew.getting(call) != getting { crew.say(.answer(.toStation, call: call, getting: getting)) }
        dismiss()
    }

    @ViewBuilder private func group(of group: RigPage.Group, on page: RigPage, picked: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(group.firehouse?.name ?? String(localized: "No station set")).font(.headline).foregroundStyle(.quiet)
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
        let others = crew.coming[call]?.getting(rig.id) ?? []
        let words = [rig.isDue ? String(localized: "Dispatched") : nil, rig.isSpare ? String(localized: "Spare") : nil, RigPage.taken(by: others)].compactMap(\.self)
        let spoken = [rig.name, rig.title, tile.isPrimary ? String(localized: "Your rig") : "", isLarge ? String(localized: "highlighted") : ""]
            + [rig.isDue ? String(localized: "Dispatched") : "", rig.isSpare ? String(localized: "Spare") : ""]
            + others.map { String(localized: "\([$0.name, $0.after(isChief: false).unit].filter { !$0.isEmpty }.joined(separator: " ")) has it") }
        let shape = RoundedRectangle(cornerRadius: tile.isHuge ? 18 : 14)
        let check = Image(systemName: "checkmark.circle.fill"), star = Image(systemName: "star.fill")
        return Button { say(page.getting(tile, in: group)) } label: {
            VStack(spacing: tile.isHuge ? 0 : 2) {
                if tile.isHuge {
                    HStack(spacing: 6) {
                        if isPicked { check }
                        star
                        if tile.isPrimary { Text("Your rig") }
                    }
                    .font(.title3.bold())
                    Text(rig.name).font(.system(size: hugeCode, weight: .heavy))
                } else {
                    HStack(spacing: 6) {
                        if isPicked { check.font(.title3) }
                        if isLarge { star.font(.title3) }
                        Text(rig.name).font(isLarge ? .largeTitle.weight(.heavy) : .title.bold())
                    }
                }
                // (each on its own line, so that a tile is only as wide as its longest)
                ForEach(words, id: \.self) { Text($0).font(tile.isHuge ? .title3.bold() : .footnote.bold()) }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6).padding(.vertical, 6)
            // (a tile in a row is as tall as its tallest neighbour)
            .frame(maxWidth: .infinity, minHeight: tile.isHuge ? 156 : isLarge ? 96 : 84, maxHeight: isLarge ? nil : .infinity)
            .foregroundStyle(isLarge ? .white : .primary)
            .background(isLarge ? Color.mine : Color(uiColor: .secondarySystemBackground), in: shape)
            .overlay { if isPicked { shape.strokeBorder(Color.primary, lineWidth: 4) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken.filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// Three across, two or one where a tile's words need the room: nothing is shrunk or cut.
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
