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

/// On Calls while 60 Control dispatches, as on any other day: one quiet line.
struct DispatchingLine: View {
    var body: some View {
        DispatchingSays { words, isOld in
            Label(words, systemImage: isOld ? "wifi.exclamationmark" : "antenna.radiowaves.left.and.right")
                .font(.footnote)
                .foregroundStyle(.quiet)
        }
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
