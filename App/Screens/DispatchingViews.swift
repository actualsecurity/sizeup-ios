import SizeUpKit
import SwiftUI

/// Across the top of every screen with calls while we dispatch ourselves. Under the maydays, and one line: it takes
/// nothing from what matters more.
struct DispatchingBar: View {
    @Environment(LiveHub.self) private var live

    var body: some View {
        if live.dispatching?.who == .pcfd {
            DispatchingSays { words, isOld in
                Label(words, systemImage: isOld ? "wifi.exclamationmark" : "megaphone.fill")
                    .font(.headline)
                    .foregroundStyle(isOld ? .black : .white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal).padding(.vertical, 8)
                    .background(isOld ? Color.stale : .ourDispatch, ignoresSafeAreaEdges: [])
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }
}

/// The middle of the bar on Calls. Always there: adding and taking it away leaves the system's small title over the
/// large one. So it says the title itself, once the large one has scrolled away.
struct CallsTop: View {
    let isSixtyControl: Bool
    let isScrolled: Bool

    var body: some View {
        if isSixtyControl {
            DispatchingTop()
        } else if isScrolled {
            Text("Calls").font(.headline).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        } else {
            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
        }
    }
}

/// In the middle of the top of Calls while 60 Control dispatches, as on any other day: a few quiet words. Shrinks before
/// it is cut off, and never pushes a button out.
private struct DispatchingTop: View {
    var body: some View {
        Text("Dispatch: 60 Control")
            .font(.footnote)
            .foregroundStyle(.quiet)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The words, with since when; with no signal, as of when they were last heard.
private struct DispatchingSays<Content: View>: View {
    @ViewBuilder let content: (String, Bool) -> Content
    @Environment(LiveHub.self) private var live

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            if let said = live.dispatching {
                let isOld = live.boardFailure != nil || live.isBoardOld(at: tick.date)
                content(words(said, isOld: isOld, at: tick.date), isOld).accessibilityElement(children: .combine)
            }
        }
    }

    private func words(_ said: Dispatching, isOld: Bool, at time: Date) -> String {
        if isOld, let heard = live.boardAsOf { return "\(said.words) · last known \(heard.day(from: live.now(time)))" }
        if let since = said.since { return "\(said.words) · since \(since.day(from: live.now(time)))" }
        return said.words
    }
}
