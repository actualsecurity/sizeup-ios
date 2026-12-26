import Foundation
import Observation
import SizeUpKit

/// Where the person is in "Site information", and what they haven't saved yet. Apart from the screens, so that leaving
/// them for a call loses nothing.
@Observable @MainActor
final class SiteSession {
    enum Step: Hashable {
        case place(SitePlace)
        case point, photo, plan, waiting
    }

    struct PointDraft {
        let place: SitePlace
        var kind: SitePointKind?
        var spot: Point
        var floor = "", note = ""
    }

    struct PhotoDraft {
        let place: SitePlace
        /// Nil until there is a picture.
        var jpeg: Data?
        var spot: Point
        var heading: Double?
        var title = "", floor = "", note = ""
    }

    struct PlanDraft {
        let place: SitePlace
        var pdf: Data?
        var kind: SiteDocumentKind?
        var title = "", floor = ""
    }

    var path: [Step] = []
    var point: PointDraft?
    var photo: PhotoDraft?
    var plan: PlanDraft?
    /// The calls that were open when these screens came up: any other is new.
    var knownCalls: Set<String> = []

    func reset() { (path, point, photo, plan, knownCalls) = ([], nil, nil, nil, []) }

    /// What would be lost by starting on `step` at `place`: an unsaved one of the same sort, of another place.
    func inTheWay(of step: Step, at place: SitePlace) -> SitePlace? {
        let held: SitePlace? = switch step {
        case .point: point?.kind == nil ? nil : point?.place
        case .photo: photo?.jpeg == nil ? nil : photo?.place
        case .plan: plan?.pdf == nil ? nil : plan?.place
        default: nil
        }
        return held == place ? nil : held
    }

    /// Goes on with the unsaved one of this place, or starts one.
    func start(_ step: Step, at place: SitePlace) {
        switch step {
        case .point: if point?.place != place || point?.kind == nil { point = PointDraft(place: place, spot: place.point) }
        case .photo: if photo?.place != place || photo?.jpeg == nil { photo = PhotoDraft(place: place, spot: place.point) }
        case .plan: if plan?.place != place || plan?.pdf == nil { plan = PlanDraft(place: place) }
        default: break
        }
        path.append(step)
    }

    /// What is begun and not saved.
    var unfinished: [(step: Step, name: String, place: SitePlace)] {
        var all: [(Step, String, SitePlace)] = []
        if let point, let kind = point.kind { all.append((.point, kind.name, point.place)) }
        if let photo, photo.jpeg != nil { all.append((.photo, "Photo", photo.place)) }
        if let plan, plan.pdf != nil { all.append((.plan, "Plan", plan.place)) }
        return all
    }

    func discard(_ step: Step) {
        switch step {
        case .point: point = nil
        case .photo: photo = nil
        case .plan: plan = nil
        default: break
        }
    }

    /// Back to the place's page, once saved.
    func done(_ step: Step) {
        discard(step)
        if path.last == step { path.removeLast() }
    }
}

extension SiteShelf {
    static var onThisPhone: SiteShelf { SiteShelf(folder: URL.applicationSupportDirectory.appending(path: "SiteWaiting", directoryHint: .isDirectory)) }
}
