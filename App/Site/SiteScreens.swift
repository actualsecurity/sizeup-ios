import SizeUpKit
import SwiftUI

/// "Site information": pick a place, see what is recorded there, add to it. A call comes first: a new one is over every
/// page of this, and going to it loses nothing typed here.
struct SiteSheet: View {
    /// Where it is over a looked-up place's page and not a sheet of the app's own: closes it, leaving that page.
    var close: (() -> Void)?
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
                            case .place(let place): SitePlaceScreen(place: place).id(place)
                            case .note: AddNoteScreen()
                            case .point: AddPointScreen()
                            case .photo: AddPhotoScreen()
                            case .plan: AddPlanScreen()
                            case .waiting: WaitingScreen()
                            case .edit(let target, let place): EditSiteScreen(target: target, place: place)
                            }
                        }
                        .closeButton(close)
                    }
                    .closeButton(close)
            }
        }
        // (the camera and all else opened from here too)
        .environment(\.isInSite, true)
        // (once: coming back from the camera, a call that came meanwhile is still news)
        .onAppear {
            guard !isSeen else { return }
            isSeen = true
            site.knownCalls = Set(live.calls.map(\.id)).union(site.path.compactMap { if case .place(let place) = $0 { place.call } else { nil } })
        }
    }
}

/// A mayday, or a call that came in since this was opened. Over everything of site information, the camera too: what is
/// being added must never hide a call.
struct NewCallBar: View {
    /// Said before leaving for the call, where something would be lost by it.
    var losing: LocalizedStringKey?
    @State private var going: (() -> Void)?
    @Environment(LiveHub.self) private var live
    @Environment(SiteSession.self) private var site
    @Environment(Route.self) private var route
    @Environment(\.isInSite) private var isInSite
    /// For what is opened from a call's page or a place's, which have no list of their own.
    @State private var atFirst: Set<String>?

    private var news: SizeUp? {
        let known = isInSite ? site.knownCalls : atFirst
        return known.flatMap { known in live.calls.first { !known.contains($0.id) } }
    }

    var body: some View {
        VStack(spacing: 1) {
            if let alarm = live.alarms.first(where: \.isUrgent) {
                // (a mayday is one tap away, whatever would be lost)
                bar(alarm.headline, asks: false) { if let call = alarm.callID { route.go(toCall: call) } else { route.show(.emergencies) } }
            }
            if let call = news {
                bar("New call: \(call.kind) · \(call.address)") { route.go(toCall: call.id) }
            }
        }
        .onAppear { if atFirst == nil { atFirst = Set(live.calls.map(\.id)) } }
        .confirmationDialog(losing ?? "", isPresented: .init { going != nil } set: { if !$0 { going = nil } }, titleVisibility: .visible) {
            Button("Go to the call", role: .destructive) { going?() }
            Button("Stay", role: .cancel) {}
        }
    }

    private func bar(_ words: String, asks: Bool = true, _ go: @escaping () -> Void) -> some View {
        Button {
            if losing == nil || !asks { go() } else { going = go }
        } label: {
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
    func closeButton(_ close: (() -> Void)?) -> some View { modifier(CloseButton(close: close)) }
}

extension EnvironmentValues {
    /// Inside site information, and in all that is opened from it.
    @Entry var isInSite = false
}

private struct CloseButton: ViewModifier {
    let close: (() -> Void)?
    @Environment(Route.self) private var route

    func body(content: Content) -> some View {
        content.toolbar { Button("Close") { if let close { close() } else { route.sheet = nil } }.tint(.primary) }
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

/// Something recorded that opens: the whole line is the button.
private struct SiteRow: View {
    let words: String
    let symbol: String
    let action: () -> Void

    var body: some View {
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
}

private struct NoteRow: View {
    let note: SiteRecord.Note

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                // (another address's is never critical here: its mark is not the red one)
                if note.category.isHazard { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(note.atAddress == nil ? Color.critical : .primary).accessibilityHidden(true) }
                Text(note.priority == .normal ? note.category.name : "\(note.category.name) · \(note.priority.name) priority")
            }
            .font(.title3.bold())
            Text(note.text).font(.title3)
            if let expires = note.expires { Text("Until \(expires.formatted(date: .abbreviated, time: .omitted))").font(.subheadline.italic()) }
            if let other = note.atAddress { Text("At \(other)").font(.subheadline.bold()) }
            else if note.isNearby { Text("May be next door").font(.subheadline.italic()) }
            if note.isReviewDue { Text("Needs review").font(.subheadline.italic()) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A photo of a place, on its page and on a call's Building tab.
struct PhotoRow: View {
    let photo: SiteRecord.Photo
    let open: () -> Void

    var body: some View { SiteRow(words: photo.facts.isEmpty ? "Photo" : photo.facts, symbol: "photo", action: open) }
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
        RemovedNote()
        if additions.unsent > 0 {
            Button {
                site.path = [.waiting]
                route.sheet = .site
            } label: {
                Label(words, systemImage: "tray.and.arrow.up.fill")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .tint(.primary)
        }
    }

    private var words: LocalizedStringKey {
        let count = additions.waiting.count + additions.unreadable.count
        if count == 0 { return additions.unsent == 1 ? "1 site addition not finished" : "\(additions.unsent) site additions not finished" }
        return count == 1 ? "1 site addition not sent yet" : "\(count) site additions not sent yet"
    }
}

/// What was deleted by itself is said, until the person has seen it.
private struct RemovedNote: View {
    @Environment(SiteAdditions.self) private var additions

    var body: some View {
        if additions.removed > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text(additions.removed == 1 ? "1 site addition was deleted from this phone: you couldn't add site information for a week."
                     : "\(additions.removed) site additions were deleted from this phone: you couldn't add site information for a week.")
                    .font(.headline)
                Button("OK") { additions.acknowledgeRemoved() }.buttonStyle(.bordered).frame(minHeight: 44)
            }
        }
    }
}

/// Asks first, at its own row.
struct DeleteButton: View {
    let question: LocalizedStringKey
    let action: () -> Void
    @State private var isAsking = false

    var body: some View {
        Button("Delete", role: .destructive) { isAsking = true }
            .buttonStyle(.bordered).frame(minWidth: 60, minHeight: 44)
            .confirmationDialog(question, isPresented: $isAsking, titleVisibility: .visible) {
                Button("Delete", role: .destructive, action: action)
            }
    }
}

// MARK: picking a place

private struct PickPlaceScreen: View {
    /// With `choose`: a place is picked for something in hand, starting here, and handed back.
    var from: Point?
    var choose: ((SitePlace) -> Void)?
    @Environment(SiteSession.self) private var site
    @Environment(LiveHub.self) private var live
    @Environment(Crew.self) private var crew
    @State private var look: SiteMap.Look?
    @State private var spot: Point?
    @State private var zoom = 0.0
    /// An address that the map was taken to, and where that is.
    @State private var named: (address: String, point: Point)?
    @State private var whereabouts = Whereabouts()
    @State private var problem: String?
    @Environment(SiteAdditions.self) private var additions
    /// The building under the cross, once the map is close and has come to rest.
    @State private var under: (spot: Point, building: SiteBuilding)?

    private var lit: SiteBuilding? { under.flatMap { $0.spot == spot && zoom >= 17 ? $0.building : nil } }

    /// Where the map opens: a firehouse, or an open call, or the whole country when there is neither.
    private var first: SiteMap.Look {
        if let point = crew.roster?.firehouses.first?.point { return .init(point: point, zoom: 14) }
        if let point = live.calls.compactMap(\.point).first { return .init(point: point, zoom: 14) }
        return .init(point: Point(latitude: 39.8, longitude: -98.6), zoom: 3)
    }

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                // (the address search goes here, once it is built: its answer goes to `show(_:at:)`)
                BigButton(title: whereabouts.isLooking ? "Finding where you are" : "Use where I am", symbol: "location.fill", isProminent: false) {
                    Task { await useHere() }
                }
                .disabled(whereabouts.isLooking)
                if let problem { Text(problem).font(.headline).foregroundStyle(Color.critical) }
            }
            .padding(.horizontal)
            SiteMap(look: look ?? first, outline: lit.flatMap { [.address, .inside].contains($0.match) ? $0.outline : nil } ?? []) { (spot, zoom) = ($0, $1) }
                .overlay { Crosshair() }
            if choose == nil {
                Unfinished()
                Unsaved()
            }
            Group {
                if let lit, [.address, .inside].contains(lit.match), !lit.label.isEmpty {
                    Label(lit.label, systemImage: "building.2.fill").font(.title3.bold())
                }
                if zoom < 15 {
                    Text("Move and zoom the map to the building").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                } else {
                    BigButton(title: "Choose this spot", symbol: "mappin") { take() }
                }
            }
            .padding(.horizontal).padding(.bottom, 8)
        }
        .navigationTitle(choose == nil ? "Site information" : "Choose on the map").navigationBarTitleDisplayMode(.inline)
        .onAppear { if let from, look == nil { show(nil, at: from) } }
        .task(id: zoom >= 17 ? spot : nil) {
            // (not for every place the map passes over)
            guard zoom >= 17, let point = spot, (try? await Task.sleep(for: .milliseconds(700))) != nil,
                  let found = (try? await additions.hub?.record(at: SitePlace(point)))?.building, !Task.isCancelled else { return }
            under = (point, found)
        }
    }

    /// Takes the map to a place, with its address where it is known by one.
    private func show(_ address: String?, at point: Point) {
        named = address.map { ($0, point) }
        look = .init(point: point, turn: (look?.turn ?? 0) + 1)
        (spot, zoom) = (point, 18)
    }

    private func useHere() async {
        problem = nil
        await whereabouts.look()
        guard let here = whereabouts.here else { return problem = "Can't find where you are. Move the map instead." }
        show(nil, at: here.point)
    }

    private func take() {
        guard let point = spot else { return }
        // (still the named place while the pin is on it)
        let address = named.flatMap { abs($0.point.latitude - point.latitude) < 0.0004 && abs($0.point.longitude - point.longitude) < 0.0005 ? $0.address : nil }
        let place = SitePlace(point, address: address ?? "")
        if let choose { choose(place) } else { site.path.append(.place(place)) }
    }
}

/// The same map, over a page that already has a place, to choose another. A call still comes first.
struct ChooseOnMap: View {
    let from: Point
    let choose: (SitePlace) -> Void
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // (a cover and not a sheet: a drag down on the map must move the map)
        VStack(spacing: 0) {
            NewCallBar()
            NavigationStack {
                PickPlaceScreen(from: from) {
                    dismiss()
                    choose($0)
                }
                .toolbar { Button("Cancel") { dismiss() }.tint(.primary) }
            }
        }
        .onChange(of: route.arrivals) { dismiss() }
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

private var noLonger: LocalizedStringKey { "Not sent: you can no longer add site information" }

/// Begun and not saved.
private struct Unfinished: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions

    var body: some View {
        ForEach(SiteDraft.Sort.allCases.compactMap { additions.drafts[$0] }.filter(\.isBegun)) { draft in
            VStack(alignment: .leading, spacing: 4) {
                if additions.isLost { Text(noLonger).font(.headline) }
                HStack {
                    if additions.isLost {
                        Text("\(draft.name), \(draft.place.title)").frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Button {
                            site.path.append(draft.step)
                        } label: {
                            Label("Finish: \(draft.name), \(draft.place.title)", systemImage: "pencil").font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }
                    DeleteButton(question: "Delete it? It was never saved.") { additions.drop(draft.sort) }
                }
                .buttonStyle(.bordered)
            }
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
    @State private var isOnMap = false
    /// Waiting for the person's yes to lose the unsaved one that is in the way.
    @State private var asking: (step: SiteSession.Step, at: SitePlace)?

    /// Without what has been found gone since it was read.
    private var shown: SiteRecord? {
        guard var shown = record else { return nil }
        let gone = site.changes.gone
        shown.notes.removeAll { gone.contains($0.recorded.target) }
        shown.points.removeAll { gone.contains($0.recorded.target) }
        shown.photos.removeAll { gone.contains($0.recorded.target) }
        shown.plans.removeAll { gone.contains($0.recorded.target) }
        return shown
    }

    private var title: String { place.address.isEmpty ? (record?.address).flatMap { $0.isEmpty ? nil : $0 } ?? place.title : place.address }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.title.bold())
                if let name = site.changes.goneName {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(name) is gone. Someone removed it, or you can no longer see it.").font(.headline)
                        Button("OK") { site.changes.acknowledgeGone() }.buttonStyle(.bordered).frame(minHeight: 44)
                    }
                }
                // (what crews should know comes first)
                if let notes = shown?.notes, !notes.isEmpty {
                    Section(title: "Address notes") {
                        ForEach(notes) { note in ItemRow(item: note.recorded, place: place) { NoteRow(note: note) } }
                    }
                }
                SiteMap(look: .init(point: place.point), points: shown?.points ?? [], photos: shown?.photos ?? [],
                        outline: site.picks[place]?.spot == false ? record?.building?.outline ?? [] : [], showsAll: true) { _, _ in } tapped: { id in
                    photo = shown?.photos.first { $0.id == id }
                }
                .frame(height: 220).clipShape(.rect(cornerRadius: 12))
                if additions.mayAdd, let building = record?.building {
                    BuildingPick(building: building, choice: site.picks[place], onMap: { isOnMap = true }) { one in
                        site.picks[place] = one
                        additions.choose(one, at: place)
                    }
                }
                // (with no answer about the building it can still be added: asked before it is sent)
                if additions.mayAdd, record?.building == nil || site.picks[place] != nil {
                    // (only what the hub takes now: it takes no files while it has nowhere to keep them)
                    if additions.offer?.notes.isEmpty == false { BigButton(title: "Add note", symbol: "note.text") { start(.note) } }
                    if additions.offer?.points.isEmpty == false { BigButton(title: "Add point", symbol: "mappin.and.ellipse") { start(.point) } }
                    if additions.offer?.documents.contains(where: { $0.code == SiteDocumentKind.photo.code }) == true {
                        BigButton(title: "Add photo", symbol: "camera.fill") { start(.photo) }
                    }
                    if additions.offer?.plans.isEmpty == false { BigButton(title: "Add plan", symbol: "doc.fill") { start(.plan) } }
                }
                Unfinished().padding(.horizontal, -16)
                Waiting(items: additions.waiting(at: place))
                recorded
            }
            .padding()
        }
        .navigationTitle("Site").navigationBarTitleDisplayMode(.inline)
        .task(id: [additions.sent, site.changes.done]) { await read() }
        .refreshable { await read() }
        .fullScreenCover(isPresented: $isOnMap) {
            ChooseOnMap(from: place.point) { new in site.moved(from: place, to: place.moved(to: new.point, address: new.address)) }
        }
        .sheet(item: $photo) { SitePhotoScreen(photo: $0) }
        .sheet(item: $plan) { SitePlanScreen(plan: $0) }
        .confirmationDialog("Delete what you haven't saved at \(asking?.at.title ?? "")?", isPresented: .init { asking != nil } set: { if !$0 { asking = nil } }, titleVisibility: .visible) {
            Button("Delete it", role: .destructive) {
                if let asking {
                    if let sort = asking.step.sort { additions.drop(sort) }
                    site.start(asking.step, at: place, additions)
                }
            }
        }
    }

    @ViewBuilder private var recorded: some View {
        if let record = shown {
            if record.isPartial { Label("Some of what's recorded couldn't be read.", systemImage: "exclamationmark.triangle.fill").font(.headline) }
            if record.isEmpty { Text("Nothing recorded here yet").foregroundStyle(.quiet) }
            if !record.points.isEmpty {
                Section(title: "Pre-plan") {
                    ForEach(record.points) { point in
                        ItemRow(item: point.recorded, place: place) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text([point.kind.name, point.floor.isEmpty ? "" : "Floor \(point.floor)"].filter { !$0.isEmpty }.joined(separator: " · ")).font(.title3.bold())
                                let words = [point.label == point.kind.name ? "" : point.label, point.note].filter { !$0.isEmpty }.joined(separator: ". ")
                                if !words.isEmpty { Text(words) }
                                if let other = point.atAddress { Text("At \(other)").font(.subheadline.bold()) }
                                else if point.isNearby { Text("May be next door").font(.subheadline.italic()) }
                                if point.isReviewDue { Text("Needs review").font(.subheadline.italic()) }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            if !record.plans.isEmpty || !record.photos.isEmpty {
                Section(title: "Documents") {
                    ForEach(record.plans) { one in
                        ItemRow(item: one.recorded, place: place) {
                            SiteRow(words: [one.atAddress.map { "At \($0)" } ?? "", one.title, one.floor.isEmpty ? "" : "Floor \(one.floor)",
                                            one.isNearby && one.atAddress == nil ? "May be next door" : ""].filter { !$0.isEmpty }.joined(separator: " · "), symbol: "doc") { plan = one }
                        }
                    }
                    ForEach(record.photos) { one in
                        ItemRow(item: one.recorded, place: place) { PhotoRow(photo: one) { photo = one } }
                    }
                }
            }
        }
        if let failure { Label("Can't read what's recorded. \(failure == .unreachable ? "No connection." : failure.title)", systemImage: "wifi.exclamationmark").font(.headline) }
        else if record == nil { ProgressView().frame(maxWidth: .infinity) }
    }

    private func start(_ step: SiteSession.Step) {
        if let held = site.inTheWay(of: step, at: place, additions) { asking = (step, held) } else { site.start(step, at: place, additions) }
    }

    private func read() async {
        do throws(HubFailure) {
            guard let hub = additions.hub else { throw .notServed }
            let read = try await hub.record(at: place)
            (record, failure) = (read, nil)
            site.changes.read(read)
            if let building = read.building {
                // (one taken before may no longer be offered there)
                let kept = site.picks[place].flatMap { was in building.choices.first { $0.id == was.id } }
                site.picks[place] = kept ?? building.obvious
            }
        } catch { failure = error }
    }
}

// MARK: what waits

/// Added here and not at the hub.
private struct Waiting: View {
    let items: [SiteItem]
    @Environment(SiteAdditions.self) private var additions
    @State private var asked: SiteItem?
    @State private var moving: SiteItem?

    private func state(of id: String) -> LocalizedStringKey {
        switch additions.stopped {
        case .signIn: return "Sign in again to send"
        case .off: return "Not sent: adding is switched off for now"
        case .mayNotAdd, nil: break
        }
        if additions.held.contains(id) { return "Upload limit reached. Sends later." }
        if additions.tried.contains(id) { return "Didn't go through. Trying again." }
        return additions.isStuck ? "Waiting for signal" : "Sending"
    }

    var body: some View {
        if !items.isEmpty || !additions.unreadable.isEmpty {
            Section(title: "Not sent yet") {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.name).font(.title3.bold())
                        if case .note = item.what { Text(item.note).lineLimit(3) }
                        let at = item.buildingName.flatMap { $0.isEmpty ? nil : $0 } ?? (item.place.address.isEmpty ? item.choice?.label ?? "" : item.place.address)
                        if !at.isEmpty { Text(at).foregroundStyle(.quiet) }
                        if additions.fileGone.contains(item.id) {
                            Text("Its file is gone from this phone. Add it again.").font(.headline)
                            delete(item.id)
                        } else if additions.isLost || additions.stopped == .mayNotAdd {
                            Text(noLonger).font(.headline)
                            delete(item.id)
                        } else if let refusal = item.refusal {
                            Text(refusal.words).font(.headline)
                            HStack {
                                if refusal == .building {
                                    Button("Which building?") { asked = item }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                                } else if refusal == .tooFar, item.spot != nil {
                                    Button("Move the pin") { moving = item }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                                } else {
                                    Button("Try again") { additions.retry(item.id) }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                                }
                                delete(item.id)
                            }
                        } else if additions.gaveUp.contains(item.id) {
                            Text("Didn't send. It's kept on this phone.").font(.headline)
                            HStack {
                                Button("Try again") { additions.retry(item.id) }.buttonStyle(.borderedProminent).frame(minHeight: 44)
                                delete(item.id)
                            }
                        } else {
                            HStack {
                                Text(state(of: item.id))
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
            .sheet(item: $asked) { WhichBuilding(item: $0) }
            .sheet(item: $moving) { MovePin(item: $0) }
        }
    }

    private func delete(_ id: String) -> some View {
        DeleteButton(question: "Delete it? It was never sent.") { additions.discard(id) }
    }
}

private struct WaitingScreen: View {
    @Environment(SiteAdditions.self) private var additions

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                RemovedNote()
                Unfinished().padding(.horizontal, -16)
                Waiting(items: additions.waiting)
                if additions.unsent == 0 { Label("All sent", systemImage: "checkmark.circle.fill").font(.title3.bold()) }
            }
            .padding()
        }
        .navigationTitle("Not sent yet").navigationBarTitleDisplayMode(.inline)
    }
}
