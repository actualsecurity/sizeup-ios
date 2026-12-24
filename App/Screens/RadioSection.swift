import SizeUpKit
import SwiftUI

/// What was said on the radio about the call, the latest first.
struct RadioSection: View {
    let lines: [RadioLine]
    @State private var isAll = false
    private let first = 6

    var body: some View {
        Section(title: "Radio") {
            ForEach(isAll ? lines : Array(lines.prefix(first))) { line in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline) {
                        if line.isEmergency { Image(systemName: "exclamationmark.triangle.fill").accessibilityLabel("Emergency") }
                        Text([line.who, line.channel].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline.bold())
                        Spacer()
                        Text(line.at.clock).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .foregroundStyle(line.isEmergency ? Color.emergency : .primary)
                    Text(line.words.isEmpty ? "No words heard" : line.words)
                }
                .accessibilityElement(children: .combine)
            }
            if lines.count > first {
                Button(isAll ? "Show fewer" : "Show all \(lines.count)") { isAll.toggle() }.frame(minHeight: 44)
            }
            Text("Written by speech-to-text. It mishears.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}
