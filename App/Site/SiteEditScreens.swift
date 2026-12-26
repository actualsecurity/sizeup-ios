import SizeUpKit
import SwiftUI

// Changing and removing what is recorded. Offered where the hub says this person may, and asked then and there: nothing
// here waits on the phone to be sent.

/// Why it wasn't done, in words.
private func words(_ problem: SiteChanges.Problem, removing: Bool) -> String {
    switch problem {
    case .noSignal: removing ? "Removing needs a signal. Nothing was removed." : "Saving needs a signal. Your changes are still here."
    case .noAnswer: "No answer came back. Try again."
    case .conflictUnread: "It changed, and what it says now can't be read yet. Try again."
    case .refused(.notAllowed): "You may not \(removing ? "remove" : "change") this. Ask a Sizeup admin."
    case .refused(.tooFar), .refused(.full): if case .refused(let why) = problem { why.words } else { "" }
    case .refused: "Not accepted."
    case .failed(.signInNeeded): "Sign in again, then try."
    case .failed(.notServed): "Changing is switched off for now."
    case .failed(let failure): "\(failure.title). Try again."
    }
}

/// What it says at the hub now, line by line.
private struct NowSays: View {
    let item: SiteRecorded
    var before: SiteFields?

    private var lines: [String] {
        let now = item.fields
        var lines = [now.kind?.name ?? "Title: \(now.title)", now.floor.isEmpty ? "No floor" : "Floor \(now.floor)", now.note.isEmpty ? "No note" : "Note: \(now.note)"]
        if item.target.sort == .document, now.point != nil { lines.append(now.heading.map { "Faces \(Heading.word($0))" } ?? "No direction") }
        if let before, before.point != now.point { lines.append(now.point == nil ? "Taken off the map" : "The pin was moved") }
        return lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines, id: \.self) { Text($0).font(.title3) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Under a recorded thing on its place's page. Nothing for one this person may not change.
struct ItemActions: View {
    let item: SiteRecorded
    let place: SitePlace
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var isAsking = false

    private var removal: SiteChanges.Removal? { site.changes.removals[item.target] }

    var body: some View {
        if item.canChange {
            VStack(alignment: .leading, spacing: 6) {
                if site.changes.edits[item.target]?.isChanged == true { Text("Your change isn't saved.").font(.headline) }
                if let removal, removal.isConflict {
                    Text("Not removed: it changed since you looked. Now it says:").font(.headline)
                    NowSays(item: removal.item)
                    HStack {
                        Button("Remove anyway", role: .destructive) { remove(removal.item) }.accessibilityLabel("Remove \(removal.item.name) anyway")
                        Button("Keep it") { site.changes.keep(item.target) }.tint(.primary)
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                } else {
                    if let problem = removal?.problem { Text(words(problem, removing: true)).font(.headline).foregroundStyle(Color.critical) }
                    HStack(spacing: 12) {
                        Button {
                            site.changes.begin(item, at: place)
                            site.path.append(.edit(item.target, place))
                        } label: { Label("Edit", systemImage: "pencil").frame(minWidth: 80, minHeight: 30) }
                        .tint(.primary)
                        .accessibilityLabel("Edit \(item.name)")
                        Button(role: .destructive) { isAsking = true } label: { Label("Remove", systemImage: "trash").frame(minWidth: 80, minHeight: 30) }
                            .accessibilityLabel("Remove \(item.name)")
                        if removal?.isSending == true { ProgressView() }
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(removal?.isSending == true)
                }
            }
            .padding(.bottom, 8)
            .confirmationDialog("Remove \(item.name)? An admin can restore it on the website.", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { remove(item) }
            }
            .closedForNews { isAsking = false }
        }
    }

    private func remove(_ item: SiteRecorded) {
        guard let hub = additions.hub else { return }
        Task { await site.changes.remove(item, at: place, from: hub) }
    }
}

/// Changes begun and not saved, to get back to.
struct Unsaved: View {
    @Environment(SiteSession.self) private var site

    var body: some View {
        ForEach(site.changes.edits.values.filter(\.isChanged).sorted { $0.item.name < $1.item.name }, id: \.item.target) { edit in
            HStack {
                // (by way of its building, where saving then shows what it says)
                Button { site.path += [.place(edit.place), .edit(edit.item.target, edit.place)] } label: {
                    Label("Not saved: \(edit.item.name), \(edit.place.title)", systemImage: "pencil").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                DeleteButton(question: "Delete your change? It was never saved.") { site.changes.drop(edit.item.target) }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal)
        }
    }
}

struct EditSiteScreen: View {
    let target: SiteTarget
    let place: SitePlace
    @Environment(SiteSession.self) private var site
    @Environment(SiteAdditions.self) private var additions
    @State private var isPickingKind = false
    @State private var isMoving = false

    private var edit: SiteChanges.Edit? { site.changes.edits[target] }

    var body: some View {
        ScrollView {
            if let edit {
                VStack(alignment: .leading, spacing: 16) {
                    if edit.before != nil { conflict(edit) }
                    fields(edit)
                    if edit.isChanged {
                        Button("Undo my changes") { site.changes.edit(target) { $0 = edit.item.fields } }.buttonStyle(.bordered).frame(minHeight: 44)
                    }
                }
                .padding()
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) { if let edit, edit.isChanged { saveBar(edit) } }
        .navigationTitle("Edit").navigationBarTitleDisplayMode(.inline)
        // (saved, found gone or left as it is at the hub)
        .onChange(of: edit == nil, initial: true) { _, isOver in if isOver { site.done(.edit(target, place)) } }
        .sheet(isPresented: $isMoving) {
            if let edit {
                PinSheet(name: edit.item.name, place: place, from: edit.mine.point) { spot in site.changes.edit(target) { $0.point = spot } }
            }
        }
    }

    private func conflict(_ edit: SiteChanges.Edit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This changed since you opened it. Now it says:").font(.headline)
            NowSays(item: edit.item, before: edit.before)
            Text("Below is yours. Save it, or keep theirs.").font(.headline)
            Button("Keep theirs") { site.changes.drop(target) }.buttonStyle(.bordered).controlSize(.large)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.stale.opacity(0.3), in: .rect(cornerRadius: 12))
    }

    @ViewBuilder private func fields(_ edit: SiteChanges.Edit) -> some View {
        if target.sort == .point {
            HStack {
                Text(edit.mine.kind?.name ?? "").font(.title2.bold())
                Spacer()
                Button("Change kind") { isPickingKind.toggle() }.buttonStyle(.bordered).frame(minHeight: 44)
            }
            if isPickingKind {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(additions.offer?.points ?? []) { kind in
                        Button {
                            site.changes.edit(target) { $0.kind = kind }
                            isPickingKind = false
                        } label: {
                            Text(kind.name).font(.title3.bold()).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 64)
                        }
                        .buttonStyle(.bordered)
                        .tint(.primary)
                    }
                }
            }
        } else {
            Words(title: "Title", text: binding(\.title, ""))
        }
        if edit.mine.point != edit.item.fields.point { Label("Pin moved", systemImage: "mappin").font(.headline) }
        BigButton(title: edit.mine.point == nil ? "Put it on the map" : "Move the pin", symbol: "mappin.and.ellipse", isProminent: false) { isMoving = true }
        if target.sort == .document, edit.mine.point != nil { Facing(heading: binding(\.heading, nil)) }
        FloorField(floor: binding(\.floor, ""))
        Words(title: "Note", text: binding(\.note, ""))
    }

    private func saveBar(_ edit: SiteChanges.Edit) -> some View {
        VStack(spacing: 8) {
            if let problem = edit.problem { Text(words(problem, removing: false)).font(.headline).foregroundStyle(Color.critical) }
            if edit.isSending {
                ProgressView().frame(minHeight: 44)
            } else {
                BigButton(title: edit.before == nil ? "Save" : "Save mine", symbol: "checkmark") {
                    guard let hub = additions.hub else { return }
                    Task { await site.changes.save(target, to: hub) }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.bar)
    }

    private func binding<Value>(_ path: WritableKeyPath<SiteFields, Value>, _ none: Value) -> Binding<Value> {
        .init { site.changes.edits[target]?.mine[keyPath: path] ?? none } set: { value in site.changes.edit(target) { $0[keyPath: path] = value } }
    }
}

/// The pin of one that is recorded, moved. The spot is taken only on the person's word.
private struct PinSheet: View {
    let name: String
    let place: SitePlace
    /// Nil: it isn't on the map yet.
    let from: Point?
    let take: (Point) -> Void
    @Environment(SiteAdditions.self) private var additions
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss
    @State private var spot: Point?
    @State private var building: SiteBuilding?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("Move the map until the cross is on it.").font(.headline)
                SiteMap(look: .init(point: from ?? place.point, zoom: 19), outline: building?.outline ?? []) { point, _ in spot = point }
                    .overlay { Crosshair() }
                BigButton(title: "Use this spot", symbol: "checkmark") {
                    // (a map that was not moved doesn't move the pin by a hair)
                    if let from {
                        if let spot, abs(spot.latitude - from.latitude) > 0.000005 || abs(spot.longitude - from.longitude) > 0.000005 { take(spot) }
                    } else {
                        take(spot ?? place.point)
                    }
                    dismiss()
                }
                .padding(.horizontal)
            }
            .padding(.bottom, 8)
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() }.tint(.primary) }
        }
        .safeAreaInset(edge: .top, spacing: 0) { NewCallBar() }
        .onChange(of: route.arrivals) { dismiss() }
        .task { building = (try? await additions.hub?.record(at: place))?.building }
    }
}
