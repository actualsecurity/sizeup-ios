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
    enum Mark { case urgent, new, unread }
    var count = 0
    /// The count in words, for VoiceOver.
    var spoken = ""
    /// Something there is new or important, or couldn't be read.
    var mark: Mark?

    var said: String {
        let marked = switch mark {
        case .urgent: String(localized: "new priority message")
        case .new: String(localized: "something new")
        case .unread: String(localized: "can't be read")
        case nil: ""
        }
        return [spoken, marked].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// At the bottom, in reach of a thumb. A tap picks: a swipe would be the map's.
struct CallTabBar: View {
    @Binding var tab: CallTab
    let news: [CallTab: TabNews]
    /// Those there are: a looked-up place has no crew and no radio.
    var tabs = CallTab.allCases

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // (with accessibility sizes, two over two: the names grow and are still whole)
        let across = typeSize.isAccessibilitySize ? 2 : tabs.count
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(Array(stride(from: 0, to: tabs.count, by: across)), id: \.self) { first in
                GridRow {
                    ForEach(tabs.dropFirst(first).prefix(across), id: \.self) { button($0, news[$0] ?? TabNews()) }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { Divider() }
    }

    private func button(_ one: CallTab, _ news: TabNews) -> some View {
        let isChosen = tab == one
        return Button { tab = one } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: one.symbol).font(.title3).frame(height: 26)
                    if news.mark != nil || news.count > 0 {
                        HStack(spacing: 2) {
                            if let mark = news.mark { Image(systemName: mark == .unread ? "questionmark" : "exclamationmark") }
                            if news.count > 0 { Text(news.count, format: .number).monospacedDigit() }
                        }
                        .font(.footnote.bold())
                        .foregroundStyle(news.mark == nil ? Color.primary : news.mark == .unread ? .black : .white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(news.mark == nil ? Color(uiColor: .systemGray5) : news.mark == .unread ? .stale : .critical, in: .capsule)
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
        .accessibilityValue(news.said)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// What the call is and where: on every tab. Before the call is read, what the alert says of it, in the same room.
struct CallHeading: View {
    let call: SizeUp?
    let alert: PushAlert?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(call?.title ?? alert?.title ?? "").font(.title3.bold()).foregroundStyle(call?.isEmergency ?? true ? Color.emergency : .primary)
                Spacer()
                if let call { if call.isOpen { Elapsed(since: call.created).font(.title3.bold()) } else { Text("Closed").foregroundStyle(.quiet) } }
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(call?.address ?? alert?.body ?? "").font(.title.bold()).textSelection(.enabled)
                    // (there even when empty: nothing under it moves when the cross street comes)
                    Text(call.map(\.crossStreets).flatMap { $0.isEmpty ? nil : $0 } ?? " ").font(.body).foregroundStyle(.quiet)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let directions = call?.directions {
                    Button { openURL(directions) } label: {
                        Image(systemName: "arrow.triangle.turn.up.right.diamond.fill").font(.title)
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(Color.accentColor, in: .rect(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Directions")
                } else {
                    Color.clear.frame(width: 56, height: 56).accessibilityHidden(true)
                }
            }
        }
    }
}

/// An alert that says more than the call as last read.
struct NewerAlert: View {
    let alert: PushAlert

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Alert from \(alert.at.clock)").font(.subheadline.bold())
            Text("\(alert.title) · \(alert.body)").font(.headline)
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.stale, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

/// Shown on the other tabs while a recording plays.
struct PauseBar: View {
    let pause: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: pause) {
                Label("Pause", systemImage: "pause.fill").font(.headline).padding(.horizontal, 16).frame(minHeight: 44)
                    .background(Color(uiColor: .secondarySystemBackground), in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pause the recording")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
    }
}

/// The critical facts, never taller than a few lines: what doesn't fit is named under them, and a tap reads it all.
struct Hazards: View {
    let facts: [Fact]
    /// How many are written out. Nil: all of them, in full (the page scrolls).
    let limit: Int?
    /// Short of room: a line to each.
    var isOneLine = false
    @Binding var isAll: Bool
    /// Those whose words don't all show.
    @State private var cut: Set<Fact.ID> = []

    var body: some View {
        // (one left over is written out: "1 more" would take nearly the room it does)
        let shown = Array(facts.prefix(limit.map { facts.count == $0 + 1 ? facts.count : $0 } ?? facts.count))
        let rest = facts.dropFirst(shown.count)
        let isCapped = limit != nil
        let isCut = shown.contains { cut.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { at, fact in
                if at > 0 { Divider().overlay(.white.opacity(0.4)) }
                HStack(spacing: 4) {
                    row(fact, at)
                    if isCapped, isOneLine { Image(systemName: "chevron.right").accessibilityHidden(true) }
                }
                .padding(.horizontal, 12).padding(.vertical, isOneLine ? 6 : 8)
            }
            if !rest.isEmpty || isCut && !isOneLine {
                Divider().overlay(.white)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        if rest.isEmpty {
                            Text("Read it all").font(.headline)
                        } else {
                            Text(isOneLine ? "+ \(rest.count) more" : "\(rest.count) more · read all").font(.headline)
                            // (their own first words: a title says only "Hazard")
                            if !isOneLine { Text(rest.map(Self.start).joined(separator: " · ")).font(.subheadline).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                        }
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
        // (whether or not anything looks cut)
        .onTapGesture { if isCapped { isAll = true } }
        .accessibilityAction(named: "Read all") { isAll = true }
    }

    @ViewBuilder private func row(_ fact: Fact, _ at: Int) -> some View {
        let report = { (isCut: Bool) in if isCut { _ = cut.insert(fact.id) } else { cut.remove(fact.id) } }
        if isOneLine {
            CutText(text: Text(fact.text.isEmpty ? fact.title : "\(fact.title): \(fact.text)").font(.headline), lines: 1, report: report)
        } else {
            // (the one written out in the leftover's place gets enough to be whole)
            FactRow(fact: fact, isCritical: true, lines: limit.map { at >= $0 ? 4 : facts.count == 1 ? 3 : 2 }, isCompact: limit != nil && facts.count > 1, report: report)
        }
    }

    /// The first words of a fact, enough to tell what it is about.
    private static func start(_ fact: Fact) -> String {
        var start = ""
        for word in fact.text.split(whereSeparator: \.isWhitespace) {
            if !start.isEmpty, start.count + word.count > 20 { return start + "…" }
            start += start.isEmpty ? String(word) : " \(word)"
        }
        return start.isEmpty ? fact.title : start
    }
}

/// Text held to some lines, which says whether that cut any of it: measured, on this phone at this size.
struct CutText: View {
    let text: Text
    let lines: Int?
    var report: (Bool) -> Void = { _ in }
    @State private var shown: CGFloat = 0
    @State private var whole: CGFloat = 0

    var body: some View {
        text.lineLimit(lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }
            .background(alignment: .topLeading) {
                text.fixedSize(horizontal: false, vertical: true).hidden().accessibilityHidden(true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
            }
            .onChange(of: whole > shown + 1, initial: true) { _, isCut in report(isCut) }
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
    var report: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if fact.title != under || fact.point != nil || fact.floor != nil || fact.isReviewDue { header }
            if let other = fact.atAddress { Text("At \(other)").font(.subheadline.bold()).lineLimit(lines.map { _ in 1 }) }

            if !fact.text.isEmpty { CutText(text: Text(fact.text).font(isCritical ? (isCompact ? .headline : .title3.weight(.semibold)) : .body), lines: lines, report: report) }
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
                    if building.mayBeAnother {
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
        let known: [String?] = [building.name.isEmpty ? nil : building.name, building.use, building.heightFeet.map { "\($0) ft" },
                                building.floorWords, building.yearBuilt.map { "Built \($0)" }]
        let said = known.compactMap(\.self)
        return said.isEmpty ? String(localized: "Use, age and size not known") : said.joined(separator: " · ")
    }
}
