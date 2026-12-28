import Foundation
import Observation
import SizeUpKit

/// Where the person is in "Site information". What they haven't saved is kept on the phone (`SiteAdditions.drafts`), so
/// that leaving for a call, or the app being ended, loses nothing.
@Observable @MainActor
final class SiteSession {
    enum Step: Hashable {
        case place(SitePlace)
        case note, point, photo, plan, waiting
        case edit(SiteTarget, SitePlace)

        var sort: SiteDraft.Sort? {
            switch self {
            case .note: .note
            case .point: .point
            case .photo: .photo
            case .plan: .plan
            default: nil
            }
        }
    }

    var path: [Step] = []
    /// The building taken for a place, while these screens are up. A new pick replaces it.
    var picks: [SitePlace: SiteChoice] = [:]
    /// The calls that were open when these screens came up: any other is new.
    var knownCalls: Set<String> = []
    /// What is being changed or removed. In memory: it outlives leaving for a call, and nothing of it is sent later.
    let changes = SiteChanges()

    func reset() {
        (path, knownCalls, picks) = ([], [], [:])
        changes.reset()
    }

    /// What would be lost by starting on `step` at `place`: a begun one of the same sort, of another place.
    func inTheWay(of step: Step, at place: SitePlace, _ additions: SiteAdditions) -> SitePlace? {
        guard let sort = step.sort, let draft = additions.drafts[sort], draft.isBegun, draft.place != place else { return nil }
        return draft.place
    }

    /// Goes on with the unsaved one of this place, or starts one.
    func start(_ step: Step, at place: SitePlace, _ additions: SiteAdditions) {
        if let sort = step.sort, additions.drafts[sort].map({ $0.place != place }) ?? true {
            var draft = SiteDraft(sort, at: place)
            draft.choice = picks[place]
            additions.begin(draft)
        }
        path.append(step)
    }

    /// Another place was chosen on the map: its page stands where the old one's did.
    func moved(from old: SitePlace, to new: SitePlace) {
        path = path.map { $0 == .place(old) ? .place(new) : $0 }
    }

    /// Back to the place's page, once saved.
    func done(_ step: Step) {
        if path.last == step { path.removeLast() }
    }
}

extension SiteDraft {
    var step: SiteSession.Step {
        switch sort {
        case .note: .note
        case .point: .point
        case .photo: .photo
        case .plan: .plan
        }
    }

    var name: String {
        switch sort {
        case .note: "Note"
        case .point: kind?.name ?? "Point"
        case .photo: "Photo"
        case .plan: "Plan"
        }
    }
}

extension SiteShelf {
    static var onThisPhone: SiteShelf { SiteShelf(folder: URL.applicationSupportDirectory.appending(path: "SiteWaiting", directoryHint: .isDirectory)) }
}
