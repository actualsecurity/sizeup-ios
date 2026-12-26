import SizeUpKit
import SwiftUI

/// Where the app is. In one place, so a tapped alert gets there whatever is open.
@Observable @MainActor
final class Route {
    enum Place { case calls, units, duty }
    enum Sheet: Hashable, Identifiable {
        case alertSettings, emergencies, incoming, listen, site
        case alert(PushAlert)
        /// Which rig the person is getting for a call.
        case rigs(SizeUp.ID)
        var id: Self { self }
    }

    var place = Place.calls
    /// The calls opened on the Calls tab.
    var calls: [SizeUp.ID] = []
    var sheet: Sheet?
    /// A call tapped on the lock screen, until the screens are there to show it.
    var linked: SizeUp.ID?
    /// Goes up when an alert or a link brings the person to a call, so that its screen starts over even when already there.
    private(set) var arrivals = 0

    init() {
        #if DEBUG
        // `SIZEUP_CALL` in the scheme opens on one call: a debug build's way straight to a screen.
        calls = [ProcessInfo.processInfo.environment["SIZEUP_CALL"]].compactMap(\.self)
        #endif
    }

    func reset() { (place, calls, sheet, linked) = (.calls, [], nil, nil) }

    func go(toCall id: SizeUp.ID) {
        sheet = nil
        place = .calls
        calls = [id]
        arrivals += 1
    }

    /// Brought to the front: whatever is over it, a camera or a picker, gets out of the way.
    func show(_ sheet: Sheet) {
        self.sheet = sheet
        arrivals += 1
    }

    /// To the alert's call, or to the alert itself while it has none.
    func go(to alert: PushAlert) {
        if let call = alert.callID {
            go(toCall: call)
        } else {
            show(.alert(alert))
        }
    }
}
