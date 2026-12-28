import CoreLocation
import PDFKit
import PhotosUI
import SizeUpKit
import SwiftUI
import UniformTypeIdentifiers

/// Save at the bottom, always in reach, and what to say when the phone couldn't keep it.
private struct SaveBar: ViewModifier {
    let isReady: Bool
    let save: () throws -> Void
    @State private var hasFailed = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isReady {
                    BigButton(title: "Save", symbol: "checkmark") { do { try save() } catch { hasFailed = true } }
                        .padding().background(.bar)
                }
            }
            .alert("Couldn't save on this phone", isPresented: $hasFailed) { Button("OK", role: .cancel) {} } message: { Text("Check that it has room, then try again.") }
    }
}

/// Floors by one tap, or typed.
struct FloorField: View {
    @Binding var floor: String

    var body: some View {
        Section(title: "Floor") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(["B2", "B1", "1", "2", "3", "4", "Roof"], id: \.self) { one in
                        Button { floor = floor == one ? "" : one } label: { Text(one).font(.title3.bold()).frame(minWidth: 36, minHeight: 36) }
                            .buttonStyle(.bordered)
                            .tint(floor == one ? .accentColor : .gray)
                            .foregroundStyle(.primary)
                            .accessibilityAddTraits(floor == one ? .isSelected : [])
                    }
                }
            }
            TextField("Other floor", text: $floor).textFieldStyle(.roundedBorder).font(.title3).frame(minHeight: 44)
                .stops($floor, at: SiteLimit.floor)
        }
    }
}

struct Words: View {
    let title: LocalizedStringKey
    @Binding var text: String
    let limit: Int

    var body: some View {
        TextField(title, text: $text, axis: .vertical).textFieldStyle(.roundedBorder).font(.title3).frame(minHeight: 44)
            .stops($text, at: limit)
    }
}

private extension View {
    /// The field stops at what is kept, so that nothing is cut off afterwards without a word.
    func stops(_ text: Binding<String>, at limit: Int) -> some View {
        onChange(of: text.wrappedValue) { _, now in if now.count > limit { text.wrappedValue = String(now.prefix(limit)) } }
    }
}

/// The map to set the spot on.
private struct Placing<Over: View>: View {
    let start: Point
    var turn = 0
    @Binding var spot: Point
    var outline: [[Point]] = []
    @ViewBuilder var over: Over
    /// Where the map was opened: not where it is moved to, or it would jump back under the finger.
    @State private var opened: Point?

    var body: some View {
        SiteMap(look: .init(point: opened ?? start, zoom: 19, turn: turn), outline: outline) { point, _ in spot = point }
            .overlay { over }
            .overlay { Crosshair() }
            .frame(height: 300)
            .clipShape(.rect(cornerRadius: 12))
            .onAppear { if opened == nil { opened = start } }
    }
}

/// Said as soon as it is so, not at Save.
private struct NotKept: View {
    let id: String
    @Environment(SiteAdditions.self) private var additions

    var body: some View {
        if additions.notKept.contains(id) {
            Text("Couldn't save the picture on this phone. Check that it has room.").font(.headline).foregroundStyle(Color.critical)
        }
    }
}

private extension SiteDraft {
    /// Nothing is lit for a place that is filed by its spot, or not yet said.
    func outline(_ building: SiteBuilding?) -> [[Point]] { choice?.spot == false ? building?.outline ?? [] : [] }
}

// MARK: a note

/// An address note: no place on the map, only which building.
struct AddNoteScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var lookup = SiteLookup.reading
    @State private var isAsking = false

    var body: some View {
        ScrollView {
            if let draft = additions.drafts[.note] {
                VStack(alignment: .leading, spacing: 16) {
                    BuildingCheck(sort: .note, lookup: $lookup, isAsking: $isAsking)
                    NoteKinds(kinds: additions.offer?.notes ?? [], picked: draft.noteKind ?? additions.offer?.notes.first) { kind in
                        additions.edit(.note) { $0.noteKind = kind }
                    }
                    Words(title: "Note", text: .init { additions.drafts[.note]?.note ?? "" } set: { words in additions.edit(.note) { $0.note = words } },
                          limit: SiteLimit.addressNote)
                    Priorities(picked: draft.priority ?? .normal) { priority in additions.edit(.note) { $0.priority = priority } }
                }
                .padding()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(SaveBar(isReady: additions.drafts[.note]?.isBegun == true && additions.mayAdd && additions.offer?.notes.isEmpty == false
                          && lookup.allowsSave(additions.drafts[.note]?.choice) && !isAsking) {
            try additions.save(.note)
            site.done(.note)
        })
        .navigationTitle("Add note").navigationBarTitleDisplayMode(.inline)
    }
}

struct NoteKinds: View {
    let kinds: [SiteNoteKind]
    let picked: SiteNoteKind?
    let pick: (SiteNoteKind) -> Void

    var body: some View {
        Section(title: "Category") {
            ForEach(kinds) { kind in
                Button { pick(kind) } label: {
                    Label(kind.name, systemImage: kind.code == picked?.code ? "largecircle.fill.circle" : "circle").font(.title3)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .tint(.primary)
                .accessibilityAddTraits(kind.code == picked?.code ? .isSelected : [])
            }
        }
    }
}

struct Priorities: View {
    let picked: SiteNotePriority
    let pick: (SiteNotePriority) -> Void

    var body: some View {
        Section(title: "Priority") {
            HStack {
                ForEach(SiteNotePriority.allCases, id: \.self) { one in
                    Button { pick(one) } label: { Text(one.name).font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 36) }
                        .buttonStyle(.bordered)
                        .tint(picked == one ? .accentColor : .gray)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(picked == one ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: a point

struct AddPointScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var lookup = SiteLookup.reading
    @State private var isAsking = false

    var body: some View {
        ScrollView {
            if let draft = additions.drafts[.point] {
                if let kind = draft.kind {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text(kind.name).font(.title2.bold())
                            Spacer()
                            Button("Change") { additions.edit(.point) { $0.kind = nil } }.buttonStyle(.bordered).frame(minHeight: 44)
                        }
                        if kind.code == "hazard", additions.offer?.notes.isEmpty == false {
                            Text("A hazard with no exact spot is better as a note.").font(.headline)
                        }
                        BuildingCheck(sort: .point, lookup: $lookup, isAsking: $isAsking)
                        Text("Move the map until the cross is on it.").font(.headline)
                        Placing(start: draft.spot, spot: binding(\.spot, draft.spot), outline: draft.outline(lookup.building)) {}
                            // (another place chosen: the map opens there)
                            .id(draft.place)
                        FloorField(floor: binding(\.floor, ""))
                        Words(title: "Note", text: binding(\.note, ""), limit: SiteLimit.note)
                    }
                    .padding()
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(additions.offer?.points ?? []) { kind in
                            Button { additions.edit(.point) { $0.kind = kind } } label: {
                                Text(kind.name).font(.title3.bold()).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 64)
                            }
                            .buttonStyle(.bordered)
                            .tint(.primary)
                        }
                    }
                    .padding()
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(SaveBar(isReady: additions.drafts[.point]?.kind != nil && additions.mayAdd && lookup.allowsSave(additions.drafts[.point]?.choice) && !isAsking) {
            try additions.save(.point)
            site.done(.point)
        })
        .navigationTitle("Add point").navigationBarTitleDisplayMode(.inline)
    }

    private func binding<Value>(_ path: WritableKeyPath<SiteDraft, Value>, _ none: Value) -> Binding<Value> {
        .init { additions.drafts[.point]?[keyPath: path] ?? none } set: { value in additions.edit(.point) { $0[keyPath: path] = value } }
    }
}

// MARK: a photo

struct AddPhotoScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var lookup = SiteLookup.reading
    @State private var isAsking = false
    @State private var isTaking = false
    @State private var isPicking = false
    @State private var picked: PhotosPickerItem?
    /// The draft the library was opened for: what it gives back goes there or nowhere.
    @State private var pickedFor: String?
    /// The draft whose picture was taken just now, so that where the phone is may be where it was taken.
    @State private var takenFor: String?
    @State private var whereabouts = Whereabouts()
    @State private var compass = Compass()
    @State private var isBusy = false
    @State private var problem: String?
    /// Moves the map anew: the person put the pin where they stood.
    @State private var turn = 0

    var body: some View {
        ScrollView {
            if let draft = additions.drafts[.photo] {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem { Text(problem).font(.headline).foregroundStyle(Color.critical) }
                    if let jpeg = additions.file(of: draft) {
                        NotKept(id: draft.id)
                        fields(draft, jpeg)
                    } else {
                        BigButton(title: "Take photo", symbol: "camera.fill") { take(draft.id) }
                        BigButton(title: "From library", symbol: "photo.on.rectangle", isProminent: false) {
                            pickedFor = draft.id
                            isPicking = true
                        }
                        if isBusy { ProgressView().frame(maxWidth: .infinity) }
                    }
                }
                .padding()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .fullScreenCover(isPresented: $isTaking, onDismiss: { compass.stop() }) {
            // (beside the camera and not over it, where it would cover one of its buttons)
            VStack(spacing: 0) {
                NewCallBar()
                Camera { picture in
                    let heading = compass.heading
                    isTaking = false
                    if let picture, let id = takenFor { Task { await use(picture, heading: heading, for: id) } }
                }
                .ignoresSafeArea(edges: .bottom)
            }
            .background(.black)
        }
        .photosPicker(isPresented: $isPicking, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item, let id = pickedFor else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return problem = "Couldn't read that picture." }
                await use(data, heading: nil, for: id)
            }
        }
        // (the camera stays: it has the bar, and may hold a picture not yet taken up)
        .closedForNews { isPicking = false }
        .modifier(SaveBar(isReady: additions.drafts[.photo]?.hasFile == true && additions.mayAdd && lookup.allowsSave(additions.drafts[.photo]?.choice) && !isAsking) {
            try additions.save(.photo)
            site.done(.photo)
        })
        .navigationTitle("Add photo").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func fields(_ draft: SiteDraft, _ jpeg: Data) -> some View {
        HStack(alignment: .top) {
            if let picture = UIImage(data: jpeg) {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 96).clipShape(.rect(cornerRadius: 8)).accessibilityLabel("Your picture")
            }
            Spacer()
            Button("Retake") {
                takenFor = nil
                additions.attach(nil, to: draft.id)
            }
            .buttonStyle(.bordered).frame(minHeight: 44)
        }
        BuildingCheck(sort: .photo, lookup: $lookup, isAsking: $isAsking)
        Text("Move the map to where you stood.").font(.headline)
        Placing(start: draft.spot, turn: turn, spot: binding(\.spot, draft.spot), outline: draft.outline(lookup.building)) {
            if let heading = draft.heading { FacingArrow(heading: heading) }
        }
        .id(draft.place)
        // (offered, never put there by itself: indoors a phone can be a street out)
        if takenFor == draft.id, let here = near(draft.place), here != draft.spot {
            BigButton(title: "Put the pin where I am", symbol: "location.fill", isProminent: false) {
                additions.edit(.photo) { $0.spot = here }
                turn += 1
            }
        }
        Facing(heading: binding(\.heading, nil))
        Words(title: "Title", text: binding(\.title, ""), limit: SiteLimit.title)
        FloorField(floor: binding(\.floor, ""))
        Words(title: "Note", text: binding(\.note, ""), limit: SiteLimit.note)
    }

    private func binding<Value>(_ path: WritableKeyPath<SiteDraft, Value>, _ none: Value) -> Binding<Value> {
        .init { additions.drafts[.photo]?[keyPath: path] ?? none } set: { value in additions.edit(.photo) { $0[keyPath: path] = value } }
    }

    /// Where the phone is, when it knows well enough and that is at this building.
    private func near(_ place: SitePlace) -> Point? {
        guard let here = whereabouts.here, here.accuracy <= 50, abs(here.point.latitude - place.latitude) < 0.002,
              abs(here.point.longitude - place.longitude) < 0.0026 else { return nil }
        return here.point
    }

    /// Where the phone is and where it faces are asked for now, as the picture is taken.
    private func take(_ id: String) {
        problem = nil
        takenFor = id
        #if DEBUG
        // (the simulated iPhone has no camera)
        if !Camera.isAvailable, ProcessInfo.processInfo.environment["SIZEUP_SITE"] != nil {
            Task { await use(SiteStandIn.invented("Invented photo"), heading: 45, for: id) }
            return
        }
        #endif
        guard Camera.isAvailable else { return problem = "This device has no camera." }
        Task { await whereabouts.look() }
        compass.start(isTrue: CLLocationManager().authorizationStatus == .authorizedWhenInUse)
        isTaking = true
    }

    private func use(_ original: Data, heading: Double?, for id: String) async {
        isBusy = true
        defer { isBusy = false }
        guard let jpeg = await Task.detached(operation: { SitePicture.jpeg(original) }).value else { return problem = "Couldn't read that picture." }
        if additions.attach(jpeg, to: id, { $0.heading = heading }) { problem = nil }
    }
}

/// On the map, from the spot toward what the picture shows.
private struct FacingArrow: View {
    let heading: Double

    var body: some View {
        Image(systemName: "arrowshape.up.fill")
            .font(.system(size: 40))
            .foregroundStyle(Color.critical)
            .shadow(color: .white, radius: 2)
            .offset(y: -52)
            .rotationEffect(.degrees(heading))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Turns the arrow: by dragging round the dial, or a step at a time.
struct Facing: View {
    @Binding var heading: Double?

    var body: some View {
        VStack(spacing: 8) {
            // (straight under the map and never behind Save: a drag on the map moves the map, not the page)
            HStack {
                turn("Turn left", "arrow.counterclockwise", -15)
                Text(heading.map { "Faces \(Heading.word($0))" } ?? "No direction set").font(.title3.bold()).frame(maxWidth: .infinity)
                turn("Turn right", "arrow.clockwise", 15)
            }
            dial
            if heading != nil {
                Button("No direction") { heading = nil }.buttonStyle(.bordered).frame(minHeight: 44)
            }
        }
    }

    private func turn(_ title: String, _ symbol: String, _ degrees: Double) -> some View {
        Button { heading = Heading.normal((heading ?? 0) + (heading == nil ? 0 : degrees)) } label: {
            Image(systemName: symbol).font(.title).frame(width: 52, height: 52)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(title)
    }

    private var dial: some View {
        ZStack {
            Circle().stroke(Color.quiet, lineWidth: 3)
            Text("N").font(.headline).offset(y: -48)
            if let heading { Image(systemName: "location.north.fill").font(.largeTitle).foregroundStyle(Color.critical).rotationEffect(.degrees(heading)) }
        }
        .frame(width: 130, height: 130)
        .contentShape(.circle)
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            heading = Heading.normal((atan2(drag.location.x - 65, 65 - drag.location.y) * 180 / .pi).rounded())
        })
        // (by VoiceOver: the two buttons beside it)
        .accessibilityHidden(true)
    }
}

// MARK: a plan

struct AddPlanScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var lookup = SiteLookup.reading
    @State private var isAsking = false
    @State private var isChoosing = false
    @State private var isScanning = false
    /// The draft the files or the scanner were opened for.
    @State private var chosenFor: String?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            if let draft = additions.drafts[.plan] {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem { Text(problem).font(.headline).foregroundStyle(Color.critical) }
                    if let pdf = additions.file(of: draft) {
                        NotKept(id: draft.id)
                        PDFPages(data: pdf).frame(height: 300).clipShape(.rect(cornerRadius: 8))
                        Button("Choose another") { additions.attach(nil, to: draft.id) }.buttonStyle(.bordered).frame(minHeight: 44)
                        if draft.isFromFiles == true { Text("Everything inside this file goes with it, hidden details too.").font(.headline) }
                        BuildingCheck(sort: .plan, lookup: $lookup, isAsking: $isAsking)
                        kinds(draft.document ?? additions.offer?.plans.first)
                        Words(title: "Title", text: binding(\.title), limit: SiteLimit.title)
                        FloorField(floor: binding(\.floor))
                    } else {
                        BigButton(title: "Choose a PDF", symbol: "folder.fill") { (chosenFor, isChoosing) = (draft.id, true) }
                        if Scanner.isAvailable { BigButton(title: "Scan with camera", symbol: "doc.viewfinder", isProminent: false) { (chosenFor, isScanning) = (draft.id, true) } }
                        #if DEBUG
                        // (the simulated iPhone has no scanner, and its Files is empty)
                        if ProcessInfo.processInfo.environment["SIZEUP_SITE"] != nil {
                            BigButton(title: "Invented plan", symbol: "doc.fill", isProminent: false) {
                                use(SitePicture.pdf([SiteStandIn.invented("Invented plan")]), for: draft.id, fromFiles: true)
                            }
                        }
                        #endif
                    }
                }
                .padding()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.pdf]) { chosen in
            guard case .success(let url) = chosen, let id = chosenFor else { return }
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > SiteLimit.bytes { problem = "That PDF is too big: 25 MB at most." }
            else { use(try? Data(contentsOf: url), for: id, fromFiles: true) }
        }
        .fullScreenCover(isPresented: $isScanning) {
            // (not closed for news: the pages scanned so far would go with it)
            VStack(spacing: 0) {
                NewCallBar(losing: "Leave the scan? Its pages will be lost.")
                Scanner { pages in
                    isScanning = false
                    guard !pages.isEmpty, let id = chosenFor else { return }
                    Task { use(await Task.detached { SitePicture.pdf(pages) }.value, for: id, fromFiles: false) }
                }
                .ignoresSafeArea(edges: .bottom)
            }
            .background(.black)
        }
        .closedForNews { isChoosing = false }
        .modifier(SaveBar(isReady: additions.drafts[.plan]?.hasFile == true && additions.mayAdd && lookup.allowsSave(additions.drafts[.plan]?.choice) && !isAsking) {
            try additions.save(.plan)
            site.done(.plan)
        })
        .navigationTitle("Add plan").navigationBarTitleDisplayMode(.inline)
    }

    private func kinds(_ picked: SiteDocumentKind?) -> some View {
        Section(title: "What it is") {
            ForEach(additions.offer?.plans ?? []) { kind in
                Button { additions.edit(.plan) { $0.document = kind } } label: {
                    Label(kind.name, systemImage: kind == picked ? "largecircle.fill.circle" : "circle").font(.title3).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .tint(.primary)
                .accessibilityAddTraits(kind == picked ? .isSelected : [])
            }
        }
    }

    private func use(_ pdf: Data?, for id: String, fromFiles: Bool) {
        guard let pdf, pdf.starts(with: Data("%PDF".utf8)) else { return problem = "Couldn't read that PDF." }
        guard pdf.count <= SiteLimit.bytes else { return problem = "That PDF is too big: 25 MB at most." }
        if additions.attach(pdf, to: id, { $0.isFromFiles = fromFiles }) { problem = nil }
    }

    private func binding(_ path: WritableKeyPath<SiteDraft, String>) -> Binding<String> {
        .init { additions.drafts[.plan]?[keyPath: path] ?? "" } set: { value in additions.edit(.plan) { $0[keyPath: path] = value } }
    }
}

/// A system picker hides the bar that tells of a call, so it closes when there is one to tell of.
private struct ClosedForNews: ViewModifier {
    let close: () -> Void
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route

    func body(content: Content) -> some View {
        content
            .onChange(of: route.arrivals) { close() }
            .onChange(of: live.urgent) { old, new in if !new.isSubset(of: old) { close() } }
            .onChange(of: Set(live.calls.map(\.id))) { old, new in if !new.isSubset(of: old) { close() } }
    }
}

extension View {
    func closedForNews(_ close: @escaping () -> Void) -> some View { modifier(ClosedForNews(close: close)) }
}

// MARK: looking at what is recorded

private struct PDFPages: UIViewRepresentable {
    let data: Data

    func makeUIView(context _: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ view: PDFView, context _: Context) {
        if view.document?.dataRepresentation()?.count != data.count { view.document = PDFDocument(data: data) }
    }
}

/// Pinched to read a sign or a panel.
private struct Zoomable: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.maximumZoomScale = 6
        scroll.delegate = context.coordinator
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.frame = scroll.bounds
        view.isAccessibilityElement = true
        view.accessibilityLabel = String(localized: "The photo")
        view.accessibilityTraits = .image
        scroll.addSubview(view)
        context.coordinator.view = view
        return scroll
    }

    func updateUIView(_: UIScrollView, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var view: UIView?
        func viewForZooming(in _: UIScrollView) -> UIView? { view }
    }
}

/// Something read from the hub and shown whole.
private struct Fetched<Content: View>: View {
    let title: String
    let read: (any SiteHub) async throws(HubFailure) -> Data
    @ViewBuilder let content: (Data) -> Content
    @Environment(SiteAdditions.self) private var additions
    @Environment(\.dismiss) private var dismiss
    @Environment(Route.self) private var route
    @State private var data: Data?
    @State private var failure: HubFailure?

    var body: some View {
        NavigationStack {
            Group {
                if let data { content(data) }
                else if let failure { ContentUnavailableView(failure.title, systemImage: "wifi.exclamationmark") }
                else { ProgressView() }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.tint(.primary) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { NewCallBar() }
        // (an alert or the bar brought the person somewhere else)
        .onChange(of: route.arrivals) { dismiss() }
        .task {
            guard let hub = additions.hub else { return failure = .notServed }
            do throws(HubFailure) { data = try await read(hub) } catch { failure = error }
        }
    }
}

struct SitePhotoScreen: View {
    let photo: SiteRecord.Photo

    var body: some View {
        Fetched(title: "Photo") { hub throws(HubFailure) in try await hub.picture(photo.id) } content: { data in
            VStack(alignment: .leading, spacing: 8) {
                if let image = UIImage(data: data) { Zoomable(image: image) }
                VStack(alignment: .leading, spacing: 4) {
                    if !photo.facts.isEmpty { Text(photo.facts).font(.title3.bold()) }
                    if !photo.note.isEmpty { Text(photo.note).font(.title3) }
                }
                .padding(.horizontal)
            }
        }
    }
}

struct SitePlanScreen: View {
    let plan: SiteRecord.Plan

    var body: some View {
        Fetched(title: plan.title.isEmpty ? "Plan" : plan.title) { hub throws(HubFailure) in try await hub.document(plan.id) } content: { data in
            if let image = UIImage(data: data) { Zoomable(image: image) } else { PDFPages(data: data) }
        }
    }
}
