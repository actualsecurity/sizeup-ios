import SizeUpKit
import SwiftUI

/// Search for an address or a named place as you type. What a pick does is the screen's that shows it.
struct PlaceSearch: View {
    let pick: (FoundPlace) -> Void
    @State private var finder: PlaceFinder
    @FocusState private var isTyping: Bool

    init(ask: @escaping @Sendable (String) async throws(HubFailure) -> FoundPlaces, pick: @escaping (FoundPlace) -> Void) {
        _finder = State(initialValue: PlaceFinder(ask: ask))
        self.pick = pick
    }

    var body: some View {
        List {
            switch finder.answer {
            case .waiting: note("Type at least 3 characters")
            case .searching: ProgressView().frame(maxWidth: .infinity)
            case .failed(let failure):
                note(failure == .notServed ? "Look-up isn't available" : "\(failure.title). \(failure.advice)")
            case .found(let found):
                if found.needsNumber {
                    Text("Give a house number").font(.headline).padding(.vertical, 8)
                } else if found.places.isEmpty {
                    note("Nothing found")
                }
                ForEach(found.places) { place in
                    Button {
                        isTyping = false
                        pick(place)
                    } label: {
                        Row(place: place)
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .listStyle(.plain)
        .safeAreaInset(edge: .top, spacing: 0) { field }
        .task(id: finder.text) { await finder.look() }
        .onAppear { isTyping = finder.text.isEmpty }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.quiet).accessibilityHidden(true)
            TextField("Address or place", text: $finder.text)
                .focused($isTyping)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .font(.title3)
                .frame(minHeight: 44)
                .accessibilityIdentifier("Address or place")
            if !finder.text.isEmpty {
                Button {
                    finder.text = ""
                    isTyping = true
                } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44).contentShape(.rect)
                }
                .foregroundStyle(.quiet)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 12)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 12))
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color(uiColor: .systemBackground))
    }

    private func note(_ words: String) -> some View {
        Text(words).foregroundStyle(.quiet).padding(.vertical, 8)
    }

    private struct Row: View {
        let place: FoundPlace

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(place.label).font(.title3.weight(.semibold))
                if !place.whereabouts.isEmpty { Text(place.whereabouts).foregroundStyle(.quiet) }
                if place.isApproximate { Text("About here").font(.subheadline.italic()) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
    }
}
