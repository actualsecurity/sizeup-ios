import SizeUpKit
import SwiftUI

/// The call's page is what is always in sight, and under it one of these at a time.
enum CallTab: CaseIterable {
    case sizeUp, building, crew, radio

    var title: LocalizedStringKey {
        switch self {
        case .sizeUp: "Size-up"
        case .building: "Building"
        case .crew: "Crew"
        case .radio: "Radio"
        }
    }

    var symbol: String {
        switch self {
        case .sizeUp: "map.fill"
        case .building: "building.2.fill"
        case .crew: "person.2.fill"
        case .radio: "antenna.radiowaves.left.and.right"
        }
    }
}

/// What a tab says of itself while another is in front.
struct TabNews: Equatable {
    var count = 0
    /// The count in words, for VoiceOver.
    var spoken = ""
    /// Something there is new and important.
    var isUrgent = false
}

/// At the bottom, in reach of a thumb. A tap picks: a swipe would be the map's.
struct CallTabBar: View {
    @Binding var tab: CallTab
    let news: [CallTab: TabNews]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(CallTab.allCases, id: \.self) { button($0, news[$0] ?? TabNews()) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { Divider() }
        // (it can't scroll: larger words would cover the call)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func button(_ one: CallTab, _ news: TabNews) -> some View {
        let isChosen = tab == one
        return Button { tab = one } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: one.symbol).font(.title3).frame(height: 26)
                    if news.isUrgent || news.count > 0 {
                        HStack(spacing: 2) {
                            if news.isUrgent { Image(systemName: "exclamationmark") }
                            if news.count > 0 { Text(news.count, format: .number).monospacedDigit() }
                        }
                        .font(.footnote.bold())
                        .foregroundStyle(news.isUrgent ? Color.white : .primary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(news.isUrgent ? Color.critical : Color(uiColor: .systemGray5), in: .capsule)
                    }
                }
                Text(one.title).font(.footnote.weight(isChosen ? .bold : .medium))
            }
            .foregroundStyle(isChosen ? Color.primary : .quiet)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(isChosen ? Color(uiColor: .secondarySystemBackground) : .clear, in: .rect(cornerRadius: 12))
            .overlay(alignment: .top) { if isChosen { Capsule().fill(Color.accentColor).frame(width: 36, height: 4) } }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(one.title))
        .accessibilityValue([news.spoken, news.isUrgent ? String(localized: "new priority message") : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityShowsLargeContentViewer { Label(one.title, systemImage: one.symbol) }
    }
}

/// What the call is and where: on every tab.
struct CallHeading: View {
    let call: SizeUp
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(call.title).font(.title3.bold()).foregroundStyle(call.isEmergency ? Color.emergency : .primary)
                Spacer()
                if call.isOpen { Elapsed(since: call.created).font(.title3.bold()) } else { Text("Closed").foregroundStyle(.quiet) }
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(call.address).font(.title.bold()).textSelection(.enabled)
                    if !call.crossStreets.isEmpty { Text(call.crossStreets).font(.body).foregroundStyle(.quiet) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let directions = call.directions {
                    Button { openURL(directions) } label: {
                        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill").font(.title)
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(Color.accentColor, in: .rect(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Directions")
                }
            }
        }
    }
}

/// The critical facts, never taller than a few lines: what doesn't fit is named under them, and one tap reads it all.
struct Hazards: View {
    let facts: [Fact]
    /// How many are written out. Nil: all of them, in full (the page scrolls).
    let limit: Int?
    @Binding var isAll: Bool

    /// The most lines each may take; the one written out in the leftover's place gets enough to be whole.
    private func lines(_ at: Int) -> Int? { limit.map { at >= $0 ? 4 : facts.count == 1 ? 3 : 2 } }

    var body: some View {
        // (one left over is written out: "1 more" would take nearly the room it does)
        let shown = Array(facts.prefix(limit.map { facts.count == $0 + 1 ? facts.count : $0 } ?? facts.count))
        let rest = facts.dropFirst(shown.count)
        // (a line holds some 36 letters)
        let isCut = !rest.isEmpty || shown.indices.contains { at in lines(at).map { shown[at].text.count > $0 * 36 } ?? false }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { at, fact in
                if at > 0 { Divider().overlay(.white.opacity(0.4)) }
                FactRow(fact: fact, isCritical: true, lines: lines(at), isCompact: limit != nil && facts.count > 1)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
            if isCut {
                Divider().overlay(.white)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(rest.isEmpty ? "Read it all" : "\(rest.count) more · read all").font(.headline)
                        // (their own first words: a title says only "Hazard")
                        if !rest.isEmpty { Text(rest.map(Self.start).joined(separator: " · ")).font(.subheadline).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
        }
        .foregroundStyle(.white)
        .background(Color.critical, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .onTapGesture { if isCut { isAll = true } }
    }
}

extension Hazards {
    /// The first words of a fact, enough to tell what it is about.
    private static func start(_ fact: Fact) -> String {
        var start = ""
        for word in fact.text.split(separator: " ") {
            if !start.isEmpty, start.count + word.count > 20 { return start + "…" }
            start += start.isEmpty ? String(word) : " \(word)"
        }
        return start.isEmpty ? fact.title : start
    }
}

/// Every critical fact in full.
struct AllHazards: View {
    let facts: [Fact]
    let address: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Hazards(facts: facts, limit: nil, isAll: .constant(false)).padding()
            }
            .navigationTitle(address)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
    }
}

struct FactRow: View {
    let fact: Fact
    var isCritical = false
    var lines: Int?
    var isCompact = false
    /// The heading it is listed under: a title that says the same is left out.
    var under = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if fact.title != under || fact.point != nil || fact.floor != nil || fact.isReviewDue { header }

            if !fact.text.isEmpty { Text(fact.text).font(isCritical ? (isCompact ? .headline : .title3.weight(.semibold)) : .body).lineLimit(lines) }
            if let nearby = fact.nearby { Text(nearby.isEmpty ? "Matched by location" : "Matched by location: \(nearby)").font(.subheadline.italic()).lineLimit(lines.map { _ in 1 }) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var header: some View {
        HStack(spacing: 8) {
            // (the same drawing as on the map)
            if fact.point != nil { Image(uiImage: MapArt.preplan(PreplanKind(code: fact.kind), side: 24)).accessibilityHidden(true) }
            if fact.title != under { Text(fact.title).font(isCritical ? .subheadline.bold() : .headline) }
            if let floor = fact.floor { Text("Level \(floor)").font(.subheadline) }
            if fact.isReviewDue { Text("Needs review").font(.subheadline.italic()) }
        }
    }
}

/// The building in a line or two; the rest of what is known of it is on its tab.
struct BuildingBrief: View {
    let building: Building
    let show: () -> Void

    var body: some View {
        Button(action: show) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Building").font(.subheadline.bold()).foregroundStyle(.quiet)
                    if !building.isAtCall {
                        Label("Nearest building. May not be this address.", systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold())
                    }
                    Text(words).font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the Building tab")
    }

    private var words: String {
        let known = [building.use, building.heightFeet.map { "\($0) ft" }, building.yearBuilt.map { "Built \($0)" }].compactMap(\.self)
        return known.isEmpty ? String(localized: "Use, age and size not known") : known.joined(separator: " · ")
    }
}
