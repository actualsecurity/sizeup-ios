import SizeUpKit
import SwiftUI

/// Where the app is. In one place, so a tapped alert gets there whatever is open.
@Observable @MainActor
final class Route {
    enum Place { case calls, map, units, duty }
    enum Sheet: Hashable, Identifiable {
        case alertSettings, emergencies, incoming, lookUp, listen, past, settings, site
        /// Who there is for a unit.
        case manning(Rig.ID)
        case alert(PushAlert)
        /// Heard or seen, with no call yet; and its alert, when that was tapped.
        case heard(PushAlert.ID, PushAlert?)
        /// Which rig the person is getting for a call.
        case rigs(SizeUp.ID)
        /// (one that was heard is one screen, however it was opened)
        var id: AnyHashable { if case .heard(let id, _) = self { AnyHashable(id) } else { AnyHashable(self) } }
    }

    var place = Place.calls
    /// The calls opened on the Calls tab.
    var calls: [SizeUp.ID] = []
    var sheet: Sheet?
    /// A notice whose alert was tapped, until the list of calls has its row open.
    var notice: SizeUp.ID?
    /// A call tapped on the lock screen, until the screens are there to show it.
    var linked: SizeUp.ID?
    /// Goes up when an alert or a link brings the person to a call, so that its screen starts over even when already there.
    private(set) var arrivals = 0

    /// A document is over the whole screen: nothing else can be shown until it has gone.
    var isViewing = false
    /// Counts up to tell the screen that has one to put it away.
    private(set) var leave = 0
    private var next: (() -> Void)?

    init() {
        #if DEBUG
        // `SIZEUP_CALL` in the scheme opens on one call: a debug build's way straight to a screen.
        calls = [ProcessInfo.processInfo.environment["SIZEUP_CALL"]].compactMap(\.self)
        #endif
    }

    func reset() {
        (place, calls, sheet, notice, linked, isViewing, next) = (.calls, [], nil, nil, nil, false, nil)
        leave += 1
    }

    /// Puts away a document that is open, then goes.
    func out(then go: @escaping () -> Void) {
        guard isViewing else { return go() }
        next = go
        leave += 1
    }

    /// The document has left the screen.
    func viewerGone() {
        isViewing = false
        let go = next
        next = nil
        go?()
    }

    /// To the list of calls.
    func goToCalls() {
        out { [self] in
            (sheet, place, calls) = (nil, .calls, [])
            // (a sheet of another tab's page would stay over them)
            arrivals += 1
        }
    }

    func go(toCall id: SizeUp.ID) {
        out { [self] in
            sheet = nil
            place = .calls
            calls = [id]
            arrivals += 1
        }
    }

    /// A notice has no page to open: its row on the list of calls, opened.
    func go(toNotice id: SizeUp.ID) {
        out { [self] in
            (sheet, place, calls, notice) = (nil, .calls, [], id)
            arrivals += 1
        }
    }

    /// Brought to the front: whatever is over it, a camera or a picker, gets out of the way.
    func show(_ sheet: Sheet) {
        out { [self] in
            self.sheet = sheet
            arrivals += 1
        }
    }

    /// To the alert's call or notice, or to what was heard, or to the alert itself while it has none of these.
    func go(to alert: PushAlert) {
        if let call = alert.callID {
            if alert.isNotice { go(toNotice: call) } else { go(toCall: call) }
        } else if alert.isHeard {
            show(.heard(alert.id, alert))
        } else {
            show(.alert(alert))
        }
    }
}
