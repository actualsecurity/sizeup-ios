import SizeUpKit
import SwiftUI

/// What is happening around the address: hazards first. Nothing at all when there is nothing.
struct OutsideSection: View {
    /// nil: not answered yet.
    let outside: Known<Outside>?
    @Environment(LiveHub.self) private var live
    @State private var opened: OutsideLine?

    var body: some View {
        // (nothing to say takes no room, nor a gap)
        if hasSomething {
            content.frame(maxWidth: .infinity, alignment: .leading).sheet(item: $opened) { More(line: $0) }
        }
    }

    private var hasSomething: Bool {
        switch outside {
        case .unread: true
        case .known(let outside): !outside.lines(now: live.now()).isEmpty
        case .notKnown, nil: false
        }
    }

    @ViewBuilder private var content: some View {
        switch outside {
        case .unread: Text("Couldn't check roads and weather. Trying again.").foregroundStyle(.quiet).frame(maxWidth: .infinity, alignment: .leading)
        case .known(let outside):
            // (by the clock too: an answer grows old while nothing comes in)
            TimelineView(.periodic(from: .now, by: 30)) { time in
                let lines = outside.lines(now: live.now(time.date))
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(lines) { line in
                            if line.more.isEmpty { Row(line: line) } else {
                                Button { opened = line } label: { Row(line: line).frame(minHeight: 44).contentShape(.rect) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(lines.contains(where: \.isWarning) ? Color.stale : Color.quiet, lineWidth: 2) }
                }
            }
        case .notKnown, nil: EmptyView()
        }
    }

    private struct More: View {
        let line: OutsideLine
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(line.more, id: \.self) { Text($0).font(.title3) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .navigationTitle("Road")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private struct Row: View {
        let line: OutsideLine

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol).font(.headline).frame(width: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    // (a closure is two lines at most; the rest is behind the tap)
                    Text(line.text).font(line.isWarning ? .headline : .body).lineLimit(line.more.isEmpty ? nil : 1)
                    if !line.detail.isEmpty { Text(line.detail).font(.subheadline).foregroundStyle(.quiet).lineLimit(line.more.isEmpty ? nil : 1) }
                }
                if !line.more.isEmpty {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(.quiet).accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
        }

        private var symbol: String {
            switch line.kind {
            case .alert: "exclamationmark.triangle.fill"
            case .road: "xmark.octagon.fill"
            case .rail: "tram.fill"
            case .highway: "road.lanes"
            case .weather: "wind"
            }
        }
    }
}

/// Under the map: who reported no closure, and a light wind.
struct QuietLine: View {
    let outside: Known<Outside>?
    @Environment(LiveHub.self) private var live

    var body: some View {
        if case .known(let outside) = outside {
            // (by the clock too, as the card: with no signal the line has to grow its "as of")
            TimelineView(.periodic(from: .now, by: 30)) { time in
                if let note = outside.quietLine(now: live.now(time.date)) {
                    Text(note).font(.subheadline).foregroundStyle(.quiet)
                }
            }
        }
    }
}
