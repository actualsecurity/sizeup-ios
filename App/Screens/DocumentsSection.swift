import SizeUpKit
import SwiftUI

/// The building's floor plans, sheets and photos.
struct DocumentsSection: View {
    /// nil for a looked-up place, which has none: nothing of it is kept.
    let call: SizeUp.ID?
    /// Asked at each download: the call may have closed since this was drawn.
    let isOpen: @MainActor () -> Bool
    let documents: Known<[SiteDocument]>
    let store: DocumentStore
    let open: (Viewable) -> Void

    var body: some View {
        Section(title: "Documents") {
            switch documents {
            case .notKnown: EmptyView()
            case .unread: Text("Couldn't read the documents. Trying again.").foregroundStyle(.quiet)
            case .known(let documents):
                if documents.isEmpty { Text("None for this building").foregroundStyle(.quiet) }
                ForEach(documents) { document in
                    Button { open(viewable(document)) } label: { Row(document: document) }.buttonStyle(.plain)
                }
            }
        }
    }

    private func viewable(_ document: SiteDocument) -> Viewable {
        let (store, call, isOpen) = (store, call, isOpen)
        return Viewable(
            id: document.id, call: call, title: document.title, pages: document.pages, firstPage: document.firstPage,
            hasPagePictures: document.hasPagePictures,
            picture: { page, progress throws(HubFailure) in
                try await store.page(page, of: document, call: call, isOpen: isOpen(), progress: progress)
            },
            file: { progress throws(HubFailure) in try await store.file(of: document, call: call, isOpen: isOpen(), progress: progress) })
    }
}

private struct Row: View {
    let document: SiteDocument

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: document.kind == "photo" ? "photo" : "doc.text").font(.title2).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title).font(.headline)
                Text(facts).font(.subheadline).foregroundStyle(.quiet)
                if document.isNearby, document.atAddress == nil { Text("Matched by location").font(.subheadline.italic()) }
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var facts: String {
        [document.atAddress.map { "At \($0)" }, document.kindName, document.floor.map { "Level \($0)" }, document.pages > 1 ? "\(document.pages) pages" : nil,
         document.isAdminOnly ? "Admins only" : nil].compactMap(\.self).joined(separator: " · ")
    }
}
