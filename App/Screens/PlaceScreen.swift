import SizeUpKit
import SwiftUI

/// What is known at a looked-up place, laid out as a call's page. No call: nothing to answer, no time running, no crew or radio.
struct PlaceScreen: View {
    let place: FoundPlace
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(Route.self) private var route
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    @State private var tab = CallTab.sizeUp
    @State private var isReadingHazards = false
    /// Here, not in the section: the place may be read anew while someone is reading a plan.
    @State private var looking: Viewable?
    /// Photos of the place, on its map and on the Building tab.
    @State private var photos: [SiteRecord.Photo] = []
    @State private var photo: SiteRecord.Photo?
    /// Site information is over this page, which stays as it was under it.
    @State private var isAtSite = false
    @State private var known: PlaceSizeUp?
    @State private var limit: Date?
    @State private var isGone = false
    @State private var failure: HubFailure?

    /// Where site information is read and added for this place.
    private var spot: SitePlace { SitePlace(place.point, address: place.detail.isEmpty ? place.label : place.detail) }
    private var reading: Reading { Reading(isActive: phase == .active, sent: additions.sent, isAtSite: isAtSite) }

    private static let tabs: [CallTab] = [.sizeUp, .building]
    /// With very large text, or the phone on its side, the top scrolls with the tabs.
    private var isLarge: Bool { typeSize.isAccessibilitySize || heightClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            if !isLarge {
                top.padding(.horizontal).padding(.vertical, 8)
                Divider()
            }
            // (all of them there, one in front, so that each keeps its place)
            ZStack {
                ForEach(Self.tabs, id: \.self) { one in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            if isLarge { top }
                            content(one)
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    .refreshable { await read() }
                    .opacity(tab == one ? 1 : 0)
                    .allowsHitTesting(tab == one)
                    .accessibilityHidden(tab != one)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { CallTabBar(tab: $tab, news: news, tabs: Self.tabs) }
        .navigationTitle("Place")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isReadingHazards) { if let call = known?.call { AllHazards(facts: call.critical, address: place.label) } }
        .fullScreenCover(item: $looking, onDismiss: {
            route.viewerGone()
            Task { [documents = live.documents] in await documents.doneLooking() }
        }) { DocumentViewer(document: $0) }
        .onChange(of: route.leave) { looking = nil }
        .sheet(item: $photo) { SitePhotoScreen(photo: $0) }
        .sheet(isPresented: $isAtSite) { SiteSheet(close: { isAtSite = false }) }
        // (a mayday or a new call is over the page, never behind a sheet of it)
        .onChange(of: Pressing(urgent: live.urgent, calls: live.calls)) { old, new in
            if new.interrupts(old) { (isReadingHazards, photo) = (false, nil) }
            // (a mayday shows over a plan too, a new call doesn't: the plan makes way for it)
            if !new.calls.isSubset(of: old.calls) { looking = nil }
        }
        // (again when the page is back in front, from site information too, and when something was sent)
        .task(id: reading) { if phase == .active, !isAtSite { await follow() } }
        .task(id: reading) {
            guard phase == .active, !isAtSite, let hub = additions.hub else { return }
            if let record = try? await hub.record(at: spot) { photos = record.photos }
        }
    }

    private var top: some View {
        let facts = known?.call.critical ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Label("Looked up. No call.", systemImage: "magnifyingglass")
                .font(.subheadline.bold()).foregroundStyle(.quiet)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(place.label).font(.title.bold()).textSelection(.enabled)
                    if !place.whereabouts.isEmpty { Text(place.whereabouts).font(.body).foregroundStyle(.quiet) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let directions = URL(string: "https://maps.apple.com/?daddr=\(place.point.latitude),\(place.point.longitude)&dirflg=d") {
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
            if place.isApproximate {
                Label("About here: estimated from nearby house numbers", systemImage: "location.magnifyingglass").font(.subheadline.bold())
            }
            if !facts.isEmpty { Hazards(facts: facts, limit: isLarge ? nil : 2, isAll: $isReadingHazards) }
        }
    }

    // (what was read stays, whatever a later read says)
    @ViewBuilder private func content(_ tab: CallTab) -> some View {
        if let known {
            let call = known.call, around = known.around
            if let limit {
                // (part of it was read before the limit: the rest waits for then)
                if known.isNotesUnread { Label("Couldn't read all notes and pre-plan.", systemImage: "exclamationmark.triangle.fill").font(.headline) }
                if !known.isWhole { Label("Look-up limit reached. Try again \(when(limit)).", systemImage: "hourglass").font(.headline) }
            } else if known.isNotesUnread {
                Label("Couldn't read all notes and pre-plan. Trying again.", systemImage: "exclamationmark.triangle.fill").font(.headline)
            }
            if tab == .sizeUp {
                LayeredMap(call: call, water: around.water, rigs: [], firehouses: crew.roster?.firehouses ?? [], name: "Map of the place",
                           photos: photos, onPhoto: { id in photo = photos.first { $0.id == id } }, height: 300)
                WaterSection(water: around.water, oldSince: failure != nil ? around.waterAsOf : nil)
                if case .known(let building) = around.building { BuildingBrief(building: building) { self.tab = .building } }
            } else {
                BuildingTab(call: call, areNotesRead: !known.isNotesUnread, around: around, photos: photos,
                            spot: spot, documentCall: nil,
                            openSite: {
                                site.path = [.place(spot)]
                                isAtSite = true
                            },
                            openDocument: {
                                route.isViewing = true
                                looking = $0
                            },
                            openPhoto: { photo = $0 })
            }
        } else if let limit {
            Label("Look-up limit reached. Try again \(when(limit)).", systemImage: "hourglass").font(.title3.weight(.semibold))
            Text("Calls are not affected.").foregroundStyle(.quiet)
        } else if isGone {
            Text("This result is out of date. Go back and search again.").font(.title3.weight(.semibold))
        } else if let failure {
            Text("\(failure.title). \(failure.advice)").font(.headline)
        } else {
            ProgressView("Loading what's known here").frame(maxWidth: .infinity)
        }
    }

    private var news: [CallTab: TabNews] {
        let notes = known?.noteCount ?? 0, documents = known?.documentCount ?? 0
        let spoken = [notes == 0 ? nil : String(localized: "\(notes) notes"),
                      documents == 0 ? nil : String(localized: "\(documents) documents")]
        return [.building: TabNews(count: notes + documents, spoken: spoken.compactMap(\.self).joined(separator: ", "))]
    }

    /// "at 15:42", and the day when it isn't today.
    private func when(_ time: Date) -> String {
        Calendar.current.isDateInToday(time) ? "at \(time.clock)" : "\(time.formatted(.dateTime.weekday(.wide))) at \(time.clock)"
    }

    /// Reads until there is a whole answer, or one that asking again won't change.
    private func follow() async {
        while !Task.isCancelled {
            if let until = limit {
                try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
                guard !Task.isCancelled, until <= .now else { continue }
                limit = nil
            }
            await read()
            if isGone || known?.isWhole == true && failure == nil { return }
            if let failure, failure != .busy, failure != .unreachable { return }
            if limit == nil { try? await Task.sleep(for: .seconds(5 + .random(in: 0...1))) }
        }
    }

    private func read() async {
        do throws(HubFailure) {
            let answer = try await live.placeSizeUp(place.id)
            guard !Task.isCancelled else { return }
            switch answer {
            case .found(let found):
                // (a part that couldn't be read this time doesn't take away what was)
                let around = found.around.keeping(known?.around)
                known = PlaceSizeUp(place: found.place, call: found.isNotesUnread ? known?.call ?? found.call : found.call,
                                    around: around, isNotesUnread: found.isNotesUnread)
                (limit, failure) = (nil, nil)
            case .limit(let until): (limit, failure) = (until, nil)
            case .gone: isGone = true
            }
        } catch {
            if !Task.isCancelled { failure = error }
        }
    }
}

/// A place is read anew when any of these changes.
private struct Reading: Equatable {
    let isActive: Bool
    let sent: Int
    let isAtSite: Bool
}
