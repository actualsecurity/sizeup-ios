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
private struct FloorField: View {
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
        }
    }
}

private struct Words: View {
    let title: LocalizedStringKey
    @Binding var text: String

    var body: some View {
        TextField(title, text: $text, axis: .vertical).textFieldStyle(.roundedBorder).font(.title3).frame(minHeight: 44)
    }
}

/// The map to set the spot on.
private struct Placing<Over: View>: View {
    let start: Point
    var turn = 0
    @Binding var spot: Point
    @ViewBuilder var over: Over
    /// Where the map was opened: not where it is moved to, or it would jump back under the finger.
    @State private var opened: Point?

    var body: some View {
        SiteMap(look: .init(point: opened ?? start, zoom: 19, turn: turn)) { point, _ in spot = point }
            .overlay { over }
            .overlay { Crosshair() }
            .frame(height: 300)
            .clipShape(.rect(cornerRadius: 12))
            .onAppear { if opened == nil { opened = start } }
    }
}

// MARK: a point

struct AddPointScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions

    var body: some View {
        ScrollView {
            if let draft = site.point {
                if let kind = draft.kind {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text(kind.name).font(.title2.bold())
                            Spacer()
                            Button("Change") { site.point?.kind = nil }.buttonStyle(.bordered).frame(minHeight: 44)
                        }
                        Text("Move the map until the cross is on it.").font(.headline)
                        Placing(start: draft.spot, spot: binding(\.spot, draft.spot)) {}
                        FloorField(floor: binding(\.floor, ""))
                        Words(title: "Note", text: binding(\.note, ""))
                    }
                    .padding()
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(additions.offer?.points ?? []) { kind in
                            Button { site.point?.kind = kind } label: {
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
        .modifier(SaveBar(isReady: site.point?.kind != nil) {
            guard let draft = site.point, let kind = draft.kind else { return }
            try additions.add(SiteItem(.point(kind), at: draft.place, spot: draft.spot, floor: draft.floor, note: draft.note))
            site.done(.point)
        })
        .navigationTitle("Add point").navigationBarTitleDisplayMode(.inline)
    }

    private func binding<Value>(_ path: WritableKeyPath<SiteSession.PointDraft, Value>, _ none: Value) -> Binding<Value> {
        .init { site.point?[keyPath: path] ?? none } set: { site.point?[keyPath: path] = $0 }
    }
}

// MARK: a photo

struct AddPhotoScreen: View {
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var isTaking = false
    @State private var picked: PhotosPickerItem?
    @State private var whereabouts = Whereabouts()
    @State private var compass = Compass()
    @State private var isBusy = false
    @State private var problem: String?
    /// Moves the map anew: the phone found where it is after the picture was taken.
    @State private var turn = 0

    var body: some View {
        ScrollView {
            if let draft = site.photo {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem { Text(problem).font(.headline).foregroundStyle(Color.critical) }
                    if let jpeg = draft.jpeg {
                        fields(draft, jpeg)
                    } else {
                        BigButton(title: "Take photo", symbol: "camera.fill") { take() }
                        PhotosPicker(selection: $picked, matching: .images) {
                            Label("From library", systemImage: "photo.on.rectangle").font(.title3.bold()).frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered).controlSize(.large)
                        if isBusy { ProgressView().frame(maxWidth: .infinity) }
                    }
                }
                .padding()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .fullScreenCover(isPresented: $isTaking, onDismiss: { compass.stop() }) {
            Camera { picture in
                let heading = compass.heading
                isTaking = false
                if let picture { Task { await use(picture, heading: heading, isNew: true) } }
            }
            .ignoresSafeArea()
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { return problem = "Couldn't read that picture." }
                await use(data, heading: nil, isNew: false)
            }
        }
        .modifier(SaveBar(isReady: site.photo?.jpeg != nil) {
            guard let draft = site.photo, let jpeg = draft.jpeg else { return }
            let item = SiteItem(.photo(title: draft.title, heading: draft.heading), at: draft.place, spot: draft.spot, floor: draft.floor, note: draft.note)
            try additions.add(item, file: jpeg)
            site.done(.photo)
        })
        .navigationTitle("Add photo").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func fields(_ draft: SiteSession.PhotoDraft, _ jpeg: Data) -> some View {
        HStack(alignment: .top) {
            if let picture = UIImage(data: jpeg) {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 96).clipShape(.rect(cornerRadius: 8)).accessibilityLabel("Your picture")
            }
            Spacer()
            Button("Retake") { site.photo?.jpeg = nil }.buttonStyle(.bordered).frame(minHeight: 44)
        }
        Text("Move the map to where you stood.").font(.headline)
        Placing(start: draft.spot, turn: turn, spot: binding(\.spot, draft.spot)) {
            if let heading = draft.heading { FacingArrow(heading: heading) }
        }
        Facing(heading: binding(\.heading, nil))
        Words(title: "Title", text: binding(\.title, ""))
        FloorField(floor: binding(\.floor, ""))
        Words(title: "Note", text: binding(\.note, ""))
    }

    private func binding<Value>(_ path: WritableKeyPath<SiteSession.PhotoDraft, Value>, _ none: Value) -> Binding<Value> {
        .init { site.photo?[keyPath: path] ?? none } set: { site.photo?[keyPath: path] = $0 }
    }

    /// Where the phone is and where it faces are asked for now, as the picture is taken.
    private func take() {
        problem = nil
        #if DEBUG
        // (the simulated iPhone has no camera)
        if !Camera.isAvailable, ProcessInfo.processInfo.environment["SIZEUP_SITE"] != nil {
            Task { await use(SiteStandIn.invented("Invented photo"), heading: 45, isNew: true) }
            return
        }
        #endif
        guard Camera.isAvailable else { return problem = "This device has no camera." }
        Task { await whereabouts.look() }
        compass.start(isTrue: CLLocationManager().authorizationStatus == .authorizedWhenInUse)
        isTaking = true
    }

    private func use(_ original: Data, heading: Double?, isNew: Bool) async {
        isBusy = true
        defer { isBusy = false }
        guard let jpeg = await Task.detached(operation: { SitePicture.jpeg(original) }).value else { return problem = "Couldn't read that picture." }
        guard var draft = site.photo else { return }
        (draft.jpeg, draft.heading, problem) = (jpeg, heading, nil)
        // Where it was taken, when the phone knows well enough and it is this building; else the place's own spot.
        if isNew, let here = whereabouts.here, here.accuracy <= 50, abs(here.point.latitude - draft.place.latitude) < 0.002,
           abs(here.point.longitude - draft.place.longitude) < 0.0026 {
            draft.spot = here.point
            turn += 1
        }
        site.photo = draft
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
private struct Facing: View {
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
    @State private var isChoosing = false
    @State private var isScanning = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            if let draft = site.plan {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem { Text(problem).font(.headline).foregroundStyle(Color.critical) }
                    if let pdf = draft.pdf {
                        PDFPages(data: pdf).frame(height: 300).clipShape(.rect(cornerRadius: 8))
                        Button("Choose another") { site.plan?.pdf = nil }.buttonStyle(.bordered).frame(minHeight: 44)
                        kinds(draft.kind ?? additions.offer?.plans.first)
                        Words(title: "Title", text: binding(\.title))
                        FloorField(floor: binding(\.floor))
                    } else {
                        BigButton(title: "Choose a PDF", symbol: "folder.fill") { isChoosing = true }
                        if Scanner.isAvailable { BigButton(title: "Scan with camera", symbol: "doc.viewfinder", isProminent: false) { isScanning = true } }
                        #if DEBUG
                        // (the simulated iPhone has no scanner, and its Files is empty)
                        if ProcessInfo.processInfo.environment["SIZEUP_SITE"] != nil {
                            BigButton(title: "Invented plan", symbol: "doc.fill", isProminent: false) {
                                use(SitePicture.pdf([SiteStandIn.invented("Invented plan")]))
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
            guard case .success(let url) = chosen else { return }
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > SiteLimit.bytes { problem = "That PDF is too big: 25 MB at most." }
            else { use(try? Data(contentsOf: url)) }
        }
        .fullScreenCover(isPresented: $isScanning) {
            Scanner { pages in
                isScanning = false
                guard !pages.isEmpty else { return }
                Task { use(await Task.detached { SitePicture.pdf(pages) }.value) }
            }
            .ignoresSafeArea()
        }
        .modifier(SaveBar(isReady: site.plan?.pdf != nil) {
            guard let draft = site.plan, let pdf = draft.pdf else { return }
            guard let kind = draft.kind ?? additions.offer?.plans.first else { throw HubFailure.notAllowed }
            try additions.add(SiteItem(.plan(kind, title: draft.title), at: draft.place, floor: draft.floor), file: pdf)
            site.done(.plan)
        })
        .navigationTitle("Add plan").navigationBarTitleDisplayMode(.inline)
    }

    private func kinds(_ picked: SiteDocumentKind?) -> some View {
        Section(title: "What it is") {
            ForEach(additions.offer?.plans ?? []) { kind in
                Button { site.plan?.kind = kind } label: {
                    Label(kind.name, systemImage: kind == picked ? "largecircle.fill.circle" : "circle").font(.title3).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .tint(.primary)
                .accessibilityAddTraits(kind == picked ? .isSelected : [])
            }
        }
    }

    private func use(_ pdf: Data?) {
        guard let pdf, pdf.starts(with: Data("%PDF".utf8)) else { return problem = "Couldn't read that PDF." }
        guard pdf.count <= SiteLimit.bytes else { return problem = "That PDF is too big: 25 MB at most." }
        site.plan?.pdf = pdf
        problem = nil
    }

    private func binding(_ path: WritableKeyPath<SiteSession.PlanDraft, String>) -> Binding<String> {
        .init { site.plan?[keyPath: path] ?? "" } set: { site.plan?[keyPath: path] = $0 }
    }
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
