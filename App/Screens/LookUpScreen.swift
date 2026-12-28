import SizeUpKit
import SwiftUI

/// Looking a place up with no call: the search, then what is known there.
struct LookUpScreen: View {
    @Environment(LiveHub.self) private var live
    @Environment(Route.self) private var route
    @Environment(\.dismiss) private var dismiss
    @State private var path: [FoundPlace] = []
    /// The calls that were open when this was: any other is news.
    @State private var seen: Set<SizeUp.ID>?

    var body: some View {
        NavigationStack(path: $path) {
            PlaceSearch(ask: { [live] text async throws(HubFailure) in try await live.places(text) }) { path = [$0] }
                .navigationTitle("Look up an address")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { done }
                .safeAreaInset(edge: .top, spacing: 0) { news }
                .navigationDestination(for: FoundPlace.self) { place in
                    PlaceScreen(place: place)
                        .id(place.id)
                        .toolbar { done }
                        .safeAreaInset(edge: .top, spacing: 0) { news }
                }
        }
        .onAppear { if seen == nil { seen = Set(live.calls.map(\.id)) } }
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
    }

    /// Over both: the maydays and a lost connection, as everywhere, and a call that has come in meanwhile.
    private var news: some View {
        let new = seen.map { live.calls.calls(since: $0) } ?? []
        return VStack(spacing: 0) {
            Banners()
            ForEach(new.prefix(2)) { NewCall(call: $0) }
            if new.count > 2 {
                Button { route.goToCalls() } label: {
                    Text("+ \(new.count - 2) more").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.critical, ignoresSafeAreaEdges: [])
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Calls")
                .overlay(alignment: .top) { Divider().overlay(.white) }
            }
        }
    }
}

private struct NewCall: View {
    let call: SizeUp
    @Environment(Route.self) private var route

    var body: some View {
        Button { route.go(toCall: call.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: "flame.fill").accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("New call: \(call.title)").font(.headline)
                    Text(call.address).font(.title3.weight(.semibold))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .foregroundStyle(.white)
            .padding(.horizontal).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Color.critical, ignoresSafeAreaEdges: [])
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement("New call: \(call.title), \(call.address)").post() }
    }
}
