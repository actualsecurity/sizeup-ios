import MapKit
import SizeUpKit
import SwiftUI

/// "Site information": pick a place, see what is recorded there, add to it. A call comes first: a new one is over every
/// page of this, and going to it loses nothing typed here.
struct SiteSheet: View {
    @Environment(SiteSession.self) private var site
    @Environment(LiveHub.self) private var live
    @State private var isSeen = false

    var body: some View {
        @Bindable var site = site
        VStack(spacing: 0) {
            NewCallBar()
            NavigationStack(path: $site.path) {
                PickPlaceScreen()
                    .navigationDestination(for: SiteSession.Step.self) { step in
                        Group {
                            switch step {
                            case .place(let place): SitePlaceScreen(place: place)
                            case .point: AddPointScreen()
                            case .photo: AddPhotoScreen()
                            case .plan: AddPlanScreen()
                            case .waiting: WaitingScreen()
                            }
                        }
                        .closeButton()
                    }
                    .closeButton()
            }
        }
        // (once: coming back from the camera, a call that came meanwhile is still news)
        .onAppear {
            guard !isSeen else { return }
            isSeen = true
            site.knownCalls = Set(live.calls.map(\.id)).union(site.path.compactMap { if case .place(let place) = $0 { place.call } else { nil } })
        }
    }
}

/// A mayday, or a call that came in since these screens were opened.
private struct NewCallBar: View {
    @Environment(LiveHub.self) private var live
    @Environment(SiteSession.self) private var site
    @Environment(Route.self) private var route

    var body: some View {
        if let alarm = live.alarms.first(where: \.isUrgent) {
            bar(alarm.headline) { if let call = alarm.callID { route.go(toCall: call) } else { route.sheet = .emergencies } }
        }
        if let call = live.calls.first(where: { !site.knownCalls.contains($0.id) }) {
            bar("New call: \(call.kind) · \(call.address)") { route.go(toCall: call.id) }
        }
    }

    private func bar(_ words: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text(words).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.headline).foregroundStyle(.white)
            .padding(.horizontal).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.critical)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// Out of these screens from any of them; what isn't saved stays.
    func closeButton() -> some View { modifier(CloseButton()) }
}

private struct CloseButton: ViewModifier {
    @Environment(Route.self) private var route

    func body(content: Content) -> some View {
        content.toolbar { Button("Close") { route.sheet = nil }.tint(.primary) }
    }
}

/// A button as wide as the screen and tall enough for a gloved thumb.
struct BigButton: View {
    let title: String
    let symbol: String
    var isProminent = true
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Label(title, systemImage: symbol).font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
        }
        .controlSize(.large)
        if isProminent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }
}

/// On a call's screen.
struct SiteButton: View {
    let waiting: Int
    let action: () -> Void

    var body: some View {
        BigButton(title: waiting == 0 ? "Site information" : "Site information · \(waiting) not sent yet", symbol: "building.2", isProminent: false, action: action)
    }
}

/// On the Calls list, under the calls.
struct NotSentRow: View {
    @Environment(SiteAdditions.self) private var additions
    @Environment(SiteSession.self) private var site
    @Environment(Route.self) private var route

    var body: some View {
        let count = additions.waiting.count + additions.unreadable.count
        if count > 0 {
            Button {
                site.path = [.waiting]
                route.sheet = .site
            } label: {
                Label(count == 1 ? "1 site addition not sent yet" : "\(count) site additions not sent yet", systemImage: "tray.and.arrow.up.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .tint(.primary)
        }
    }
}

// MARK: picking a place

private struct PickPlaceScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @State private var words = ""
    @State private var found: [FoundPlace]?
    @State private var look: SiteMap.Look?
    @State private var spot: Point?
    @State private var zoom = 0.0
    /// What was searched for, and where that is.
    @State private var named: (address: String, point: Point)?
    @State private var whereabouts = Whereabouts()
    @State private var problem: String?
    @FocusState private var isTyping: Bool

    /// Where the map opens: a firehouse, or an open call, or the whole country when there is neither.
    private var first: SiteMap.Look {
        if let point = crew.roster?.firehouses.first?.point { return .init(point: point, zoom: 14) }
        if let point = live.calls.compactMap(\.point).first { return .init(point: point, zoom: 14) }
        return .init(point: Point(latitude: 39.8, longitude: -98.6), zoom: 3)
    }

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                TextField("Address or place", text: $words)
                    .font(.title3).textFieldStyle(.roundedBorder).frame(minHeight: 44)
                    .submitLabel(.search).focused($isTyping).onSubmit { Task { await search() } }
                BigButton(title: whereabouts.isLooking ? "Finding where you are" : "Use where I am", symbol: "location.fill", isProminent: false) {
                    Task { await useHere() }
                }
                .disabled(whereabouts.isLooking)
                if let problem { Text(problem).font(.headline).foregroundStyle(Color.critical) }
            }
            .padding(.horizontal)
            if let found {
                List {
                    if found.isEmpty { Text("Nothing found").font(.headline) }
                    ForEach(found) { place in
                        Button {
                            (self.found, named) = (nil, (place.name, place.point))
                            show(place.point)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(place.name).font(.title3.bold())
                                if !place.detail.isEmpty { Text(place.detail).foregroundStyle(.quiet) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        }
                        .tint(.primary)
                    }
                }
                .listStyle(.plain)
            } else {
                SiteMap(look: look ?? first) { (spot, zoom) = ($0, $1) }
                    .overlay { Crosshair() }
                Unfinished()
                BigButton(title: zoom < 15 && named == nil ? "Zoom in to the building" : "Choose this spot", symbol: "mappin") { choose() }
                    .disabled(zoom < 15 && named == nil)
                    .padding(.horizontal).padding(.bottom, 8)
            }
        }
        .navigationTitle("Site information").navigationBarTitleDisplayMode(.inline)
    }

    private func show(_ point: Point) {
        look = .init(point: point, turn: (look?.turn ?? 0) + 1)
        (spot, zoom) = (point, 18)
    }

    private func useHere() async {
        (problem, found) = (nil, nil)
        isTyping = false
        await whereabouts.look()
        guard let here = whereabouts.here else { return problem = "Can't find where you are. Move the map instead." }
        named = nil
        show(here.point)
    }

    private func search() async {
        problem = nil
        do { found = try await FoundPlace.matching(words, near: spot) } catch { problem = "Can't search. Move the map instead." }
    }

    private func choose() {
        let point = spot ?? named?.point ?? first.point
        // (still the searched place while the pin is on it)
        let address = named.flatMap { abs($0.point.latitude - point.latitude) < 0.0004 && abs($0.point.longitude - point.longitude) < 0.0005 ? $0.address : nil }
        site.path.append(.place(SitePlace(point, address: address ?? "")))
    }
}

/// The spot the map is set by.
struct Crosshair: View {
    var body: some View {
        Image(systemName: "plus.viewfinder")
            .font(.system(size: 44, weight: .semibold))
            .foregroundStyle(.black)
            .shadow(color: .white, radius: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct FoundPlace: Identifiable {
    let id = UUID()
    let name, detail: String
    let point: Point

    /// Apple's search; the words typed go to Apple. Invented answers for the screen tests.
    static func matching(_ words: String, near: Point?) async throws -> [FoundPlace] {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SIZEUP_SITE"] != nil {
            return [FoundPlace(name: "100 Example Ave", detail: "Exampleville", point: Point(latitude: 41.5, longitude: -73.5))]
        }
        #endif
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = words
        if let near {
            request.region = MKCoordinateRegion(center: .init(latitude: near.latitude, longitude: near.longitude), latitudinalMeters: 20000, longitudinalMeters: 20000)
        }
        let answer = try await MKLocalSearch(request: request).start()
        return answer.mapItems.prefix(10).map { item in
            let coordinate = item.placemark.coordinate
            return FoundPlace(name: item.name ?? words, detail: item.placemark.title ?? "", point: Point(latitude: coordinate.latitude, longitude: coordinate.longitude))
        }
    }
}

/// Begun and not saved.
private struct Unfinished: View {
    @Environment(SiteSession.self) private var site

    var body: some View {
        ForEach(site.unfinished, id: \.step) { one in
            HStack {
                Button {
                    site.path.append(one.step)
                } label: {
                    Label("Finish: \(one.name), \(one.place.title)", systemImage: "pencil").font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Button("Delete", role: .destructive) { site.discard(one.step) }.frame(minWidth: 60, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .padding(.horizontal)
        }
    }
}

// MARK: one place

private struct SitePlaceScreen: View {
    let place: SitePlace
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var record: SiteRecord?
    @State private var failure: HubFailure?
    @State private var photo: SiteRecord.Photo?
    @State private var plan: SiteRecord.Plan?
    /// Waiting for the person's yes to lose the unsaved one that is in the way.
    @State private var asking: (step: SiteSession.Step, at: SitePlace)?

    private var title: String { place.address.isEmpty ? (record?.address).flatMap { $0.isEmpty ? nil : $0 } ?? place.title : place.address }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.title.bold())
                SiteMap(look: .init(point: place.point), points: record?.points ?? [], photos: record?.photos ?? []) { _, _ in } tapped: { id in
                    photo = record?.photos.first { $0.id == id }
                }
                .frame(height: 220).clipShape(.rect(cornerRadius: 12))
                if additions.mayAdd {
                    BigButton(title: "Add point", symbol: "mappin.and.ellipse") { start(.point) }
                    BigButton(title: "Add photo", symbol: "camera.fill") { start(.photo) }
                    BigButton(title: "Add plan", symbol: "doc.fill") { start(.plan) }
                }
                Unfinished().padding(.horizontal, -16)
                Waiting(items: additions.waiting(at: place))
                recorded
            }
            .padding()
        }
        .navigationTitle("Site").navigationBarTitleDisplayMode(.inline)
        .task(id: additions.sent) { await read() }
        .refreshable { await read() }
        .sheet(item: $photo) { SitePhotoScreen(photo: $0) }
        .sheet(item: $plan) { SitePlanScreen(plan: $0) }
        .confirmationDialog("Delete what you haven't saved at \(asking?.at.title ?? "")?", isPresented: .init { asking != nil } set: { if !$0 { asking = nil } }, titleVisibility: .visible) {
            Button("Delete it", role: .destructive) {
                if let asking {
                    site.discard(asking.step)
                    site.start(asking.step, at: place)
                }
            }
        }
    }

    @ViewBuilder private var recorded: some View {
        if let record {
            if record.isPartial { Label("Some of what's recorded couldn't be read.", systemImage: "exclamationmark.triangle.fill").font(.headline) }
            if record.isEmpty { Text("Nothing recorded here yet").foregroundStyle(.quiet) }
            if !record.points.isEmpty {
                Section(title: "Points") {
                    ForEach(record.points) { point in
                        VStack(alignment: .leading, spacing: 2) {
                            Text([point.kind.name, point.floor.isEmpty ? "" : "Floor \(point.floor)"].filter { !$0.isEmpty }.joined(separator: " · ")).font(.title3.bold())
                            let words = [point.label == point.kind.name ? "" : point.label, point.note].filter { !$0.isEmpty }.joined(separator: ". ")
                            if !words.isEmpty { Text(words) }
                            if point.isNearby { Text("May be next door").font(.subheadline.italic()) }
                            if point.isReviewDue { Text("Needs review").font(.subheadline.italic()) }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !record.photos.isEmpty {
                Section(title: "Photos") {
                    ForEach(record.photos) { one in
                        row(one.facts.isEmpty ? "Photo" : one.facts, symbol: "photo") { photo = one }
                    }
                }
            }
            if !record.plans.isEmpty {
                Section(title: "Plans") {
                    ForEach(record.plans) { one in
                        row([one.title, one.floor.isEmpty ? "" : "Floor \(one.floor)", one.isNearby ? "May be next door" : ""].filter { !$0.isEmpty }.joined(separator: " · "), symbol: "doc") { plan = one }
                    }
                }
            }
        }
        if let failure { Label("Can't read what's recorded. \(failure == .unreachable ? "No connection." : failure.title)", systemImage: "wifi.exclamationmark").font(.headline) }
        else if record == nil { ProgressView().frame(maxWidth: .infinity) }
    }

    private func row(_ words: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(words, systemImage: symbol).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.title3).frame(maxWidth: .infinity, minHeight: 56).contentShape(.rect)
        }
        .tint(.primary)
    }

    private func start(_ step: SiteSession.Step) {
        if let held = site.inTheWay(of: step, at: place) { asking = (step, held) } else { site.start(step, at: place) }
    }

    private func read() async {
        do throws(HubFailure) {
            guard let hub = additions.hub else { throw .notServed }
            let read = try await hub.record(at: place)
            (record, failure) = (read, nil)
        } catch { failure = error }
    }
}

// MARK: what waits

/// Added here and not at the hub.
private struct Waiting: View {
    let items: [SiteItem]
    @Environment(SiteAdditions.self) private var additions
    @State private var deleting: String?

    var body: some View {
        if !items.isEmpty || !additions.unreadable.isEmpty {
            Section(title: "Not sent yet") {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name).font(.title3.bold())
                        if !item.place.address.isEmpty { Text(item.place.address).foregroundStyle(.quiet) }
                        if additions.fileGone.contains(item.id) {
                            Text("Its file is gone from this phone. Add it again.").font(.headline)
                            delete(item.id)
                        } else if let refusal = item.refusal {
                            Text(refusal.words).font(.headline)
                            HStack {
                                Button("Try again") { additions.retry(item.id) }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                                delete(item.id)
                            }
                        } else {
                            HStack {
                                Text(additions.held.contains(item.id) ? "Upload limit reached. Sends later." : additions.isStuck ? "Waiting for signal" : "Sending")
                                Spacer()
                                delete(item.id)
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.stale.opacity(0.3), in: .rect(cornerRadius: 12))
                }
                ForEach(additions.unreadable, id: \.self) { id in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("One addition can't be read").font(.headline)
                        delete(id)
                    }
                }
                Text("Kept on this phone. Sends while the app is open.").font(.subheadline).foregroundStyle(.quiet)
            }
            .confirmationDialog("Delete it? It was never sent.", isPresented: .init { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { if let deleting { additions.discard(deleting) } }
            }
        }
    }

    private func delete(_ id: String) -> some View {
        Button("Delete", role: .destructive) { deleting = id }.buttonStyle(.bordered).frame(minHeight: 44)
    }
}

private struct WaitingScreen: View {
    @Environment(SiteAdditions.self) private var additions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Waiting(items: additions.waiting)
                if additions.waiting.isEmpty, additions.unreadable.isEmpty { Label("All sent", systemImage: "checkmark.circle.fill").font(.title3.bold()) }
            }
            .padding()
        }
        .navigationTitle("Not sent yet").navigationBarTitleDisplayMode(.inline)
    }
}
