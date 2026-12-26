import SizeUpKit
import SwiftUI

/// What is known at a looked-up place, in the order of a call's screen. No call: nothing to answer and no time running.
struct PlaceScreen: View {
    let place: FoundPlace
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    @State private var known: PlaceSizeUp?
    @State private var limit: Date?
    @State private var isGone = false
    @State private var failure: HubFailure?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heading
                // (what was read stays, whatever a later read says)
                if let known {
                    sections(known)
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
            .padding()
        }
        .navigationTitle("Look-up")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await read() }
        .task(id: phase == .active) { if phase == .active { await follow() } }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Looked up. No call.", systemImage: "magnifyingglass")
                .font(.subheadline.bold()).foregroundStyle(.quiet)
            Text(place.label).font(.title.bold()).textSelection(.enabled)
            if !place.whereabouts.isEmpty { Text(place.whereabouts).font(.title3).foregroundStyle(.quiet) }
            if place.isApproximate {
                Label("About here: estimated from nearby house numbers", systemImage: "location.magnifyingglass").font(.subheadline.bold())
            }
            if let directions = URL(string: "https://maps.apple.com/?daddr=\(place.point.latitude),\(place.point.longitude)&dirflg=d") {
                Button { openURL(directions) } label: {
                    Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill").frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder private func sections(_ known: PlaceSizeUp) -> some View {
        let call = known.call, around = known.around
        if !call.critical.isEmpty { Critical(facts: call.critical) }
        if known.isNotesUnread {
            Label("Couldn't read all notes and pre-plan. Trying again.", systemImage: "exclamationmark.triangle.fill").font(.headline)
        }
        LayeredMap(call: call, water: around.water, rigs: [], firehouses: crew.roster?.firehouses ?? [], name: "Map of the place")
        WaterSection(water: around.water, oldSince: failure != nil ? around.waterAsOf : nil)
        BuildingSection(building: around.building)
        FactSections(call: call)
        if !known.isNotesUnread, call.facts.isEmpty { Text("No notes or pre-plan for this address").foregroundStyle(.quiet) }
        HistorySection(history: around.history)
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
