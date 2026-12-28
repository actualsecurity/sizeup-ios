import SizeUpKit
import SwiftUI

/// The Building tab of a call's page and of a looked-up place's: what is on the building, one view for both, so that what
/// the department adds shows the same way on each. Its parts stand in the page's own stack.
struct BuildingTab: View {
    /// What was read: the call's, or the looked-up place's in the shape of one.
    let call: SizeUp
    /// Only then is it said that there are no notes.
    let areNotesRead: Bool
    let around: Surroundings?
    let photos: [SiteRecord.Photo]
    /// Where "Site information" opens; nil with no spot to open it at.
    let spot: SitePlace?
    /// The call that documents are kept for while it is open; nil for a looked-up place: nothing of those is kept.
    let documentCall: SizeUp.ID?
    let openSite: () -> Void
    let openDocument: (Viewable) -> Void
    let openPhoto: (SiteRecord.Photo) -> Void
    @Environment(LiveHub.self) private var live
    @Environment(SiteAdditions.self) private var additions

    /// What the tab says of itself: the same count on a call and on a looked-up place.
    static func news(_ call: SizeUp, around: Surroundings?, mark: TabNews.Mark? = nil) -> TabNews {
        let (notes, documents) = call.buildingCounts(around)
        let spoken = [notes == 0 ? nil : String(localized: "\(notes) notes"),
                      documents == 0 ? nil : String(localized: "\(documents) documents")]
        return TabNews(count: notes + documents, spoken: spoken.compactMap(\.self).joined(separator: ", "), mark: mark)
    }

    var body: some View {
        if !call.critical.isEmpty { Section(title: "Critical") { Hazards(facts: call.critical, limit: nil, isAll: .constant(false)) } }
        if additions.mayAdd, let spot { SiteButton(waiting: additions.waiting(at: spot).count, action: openSite) }
        FactSections(call: call)
        if areNotesRead, call.facts.isEmpty { Text("No notes or pre-plan for this address").foregroundStyle(.quiet) }
        // (not where all that's around couldn't be read: the sections below say that already)
        if let around, around.documents != .notKnown, around.documents != .unread || around.building != .unread {
            DocumentsSection(call: documentCall, isOpen: { documentCall.map { live.call($0)?.isOpen == true } ?? false },
                             documents: around.documents, store: live.documents, open: openDocument)
        }
        if !photos.isEmpty { Section(title: "Photos") { ForEach(photos) { one in PhotoRow(photo: one) { openPhoto(one) } } } }
        if let around { BuildingSection(building: around.building) }
        if let around { HistorySection(history: around.history) }
    }
}
