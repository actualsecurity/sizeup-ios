import ActivityKit
import SizeUpLock
import SwiftUI
import WidgetKit

@main
struct SizeupWidgets: WidgetBundle {
    var body: some Widget { CallActivity() }
}

/// The open calls on the lock screen and in the Dynamic Island. It reads nothing itself: the app hands it everything.
struct CallActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallAttributes.self) { context in
            let card = context.state.naming(context.attributes.call)
            LockScreenCard(card: card, isOld: context.isStale)
                .widgetURL(LockedCall.link(to: card.calls.first?.id ?? ""))
        } dynamicIsland: { context in
            let card = context.state.naming(context.attributes.call)
            let call = card.calls.first
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(call?.type ?? "").font(.headline).foregroundStyle(call?.isEmergency == true ? Color.emergency : .white).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) { if let call { Running(since: call.opened).font(.headline) } }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let alarm = card.alarm { AlarmLine(alarm: alarm) }
                        if let call, !call.address.isEmpty { Text(call.address).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.7) }
                        if card.open > 1 { Text("\(card.open) calls open").font(.subheadline.bold()) }
                        if let call { Footer(call: call, asOf: card.asOf, isOld: context.isStale) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Sign(card: card, isOld: context.isStale)
                    if card.open > 1 { Text("\(card.open)").font(.headline).accessibilityLabel("\(card.open) calls open") }
                }
            } compactTrailing: {
                if let call { Running(since: call.opened).frame(maxWidth: 52) }
            } minimal: {
                Sign(card: card, isOld: context.isStale)
            }
            .widgetURL(LockedCall.link(to: call?.id ?? ""))
        }
    }
}

/// At most 160 points high. One call: its type and running time, address, answers and age. More: the first two, each
/// with its own, how many more, and one age. A mayday is over them all; to make room for it, each call's answer moves up
/// beside its type, which is cut short before an address ever is.
private struct LockScreenCard: View {
    let card: LockedCard
    let isOld: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let alarm = card.alarm { AlarmLine(alarm: alarm).padding(.bottom, 2) }
            if card.open == 1, let call = card.calls.first {
                One(call: call, asOf: card.asOf, isOld: isOld)
            } else {
                ForEach(card.calls, id: \.id) { call in
                    if call.id != card.calls.first?.id { Rectangle().fill(.white.opacity(0.35)).frame(height: 1).padding(.vertical, 3) }
                    Row(call: call, isTight: card.alarm != nil)
                }
                HStack(alignment: .firstTextBaseline) {
                    if card.more > 0 {
                        Link(destination: LockedCall.listLink) {
                            Text("+ \(card.more) more \(card.more == 1 ? "call" : "calls")").font(.subheadline.bold())
                        }
                    }
                    Spacer()
                    AsOf(asOf: card.asOf, isOld: isOld)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, card.open == 1 ? 12 : 8)
        // Black by day and by night: the same words read the same, and red on it stays red.
        .foregroundStyle(.white)
        .activityBackgroundTint(.black.opacity(0.85))
        .activitySystemActionForegroundColor(.white)
        // (more would push an address off the card)
        .dynamicTypeSize(...(card.open == 1 ? DynamicTypeSize.xxLarge : .large))
    }
}

private struct One: View {
    let call: LockedCall
    let asOf: Double
    let isOld: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(call.type).font(.headline).foregroundStyle(call.isEmergency ? Color.emergency : .white).lineLimit(1)
            Spacer()
            Running(since: call.opened).font(.title3.bold())
        }
        if !call.address.isEmpty { Text(call.address).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.6) }
        Footer(call: call, asOf: asOf, isOld: isOld).padding(.top, 4)
    }
}

/// One of two calls. A tap on it opens it.
private struct Row: View {
    let call: LockedCall
    /// A mayday is on the card.
    let isTight: Bool

    var body: some View {
        Link(destination: LockedCall.link(to: call.id) ?? LockedCall.listLink) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(call.type).foregroundStyle(call.isEmergency ? Color.emergency : .white)
                        .font(.subheadline.bold()).lineLimit(1)
                    if isTight, !answers.isEmpty { Text(answers).font(.subheadline).lineLimit(1).layoutPriority(1) }
                    Spacer(minLength: 0)
                    Running(since: call.opened).font(.subheadline.bold()).frame(width: 64, alignment: .trailing)
                }
                if !call.address.isEmpty { Text(call.address).font(.title3.bold()).lineLimit(1).minimumScaleFactor(0.6) }
                if !isTight, !answers.isEmpty { Text(answers).font(.subheadline).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var answers: String {
        [call.answer.map { $0.isEmpty ? "Not answered" : $0 }, call.coming.map { "\($0) coming" }].compactMap(\.self).joined(separator: " · ")
    }
}

private struct AlarmLine: View {
    let alarm: LockedCard.Alarm

    var body: some View {
        Label(alarm.isDrill ? "DRILL · \(alarm.words)" : alarm.words, systemImage: "exclamationmark.triangle.fill")
            .font(.headline).lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alarm.isDrill ? Color.drill : .critical, in: .rect(cornerRadius: 6))
    }
}

/// The person's answer, how many are coming, and how old all of it is.
private struct Footer: View {
    let call: LockedCall
    let asOf: Double
    let isOld: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text([call.answer.flatMap { $0.isEmpty ? nil : $0 }, call.coming.map { "\($0) coming" }].compactMap(\.self).joined(separator: " · "))
                .font(.subheadline.bold()).lineLimit(2)
            Spacer()
            AsOf(asOf: asOf, isOld: isOld)
        }
    }
}

private struct AsOf: View {
    let asOf: Double
    let isOld: Bool

    var body: some View {
        // (the app isn't reading the hub: a mayday, a new call or a close would not show here)
        Text(isOld ? "Tap to update · as of \(clock)" : "as of \(clock)")
            .font(.subheadline.bold()).monospacedDigit().lineLimit(1)
            .foregroundStyle(isOld ? .black : .white.opacity(0.75))
            .padding(.horizontal, isOld ? 6 : 0)
            .background(isOld ? Color.stale : .clear, in: .rect(cornerRadius: 4))
            .layoutPriority(1)
    }

    /// 24-hour, as it is said on the radio.
    private var clock: String {
        Date(timeIntervalSince1970: asOf).formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: .current, calendar: .init(identifier: .gregorian)))
    }
}

/// Counts up by itself, with the app running or not.
private struct Running: View {
    let since: Double

    var body: some View {
        let start = Date(timeIntervalSince1970: since)
        // (iOS keeps a Live Activity for 8 hours)
        Text(timerInterval: start...start.addingTimeInterval(8 * 3600), countsDown: false)
            .monospacedDigit().multilineTextAlignment(.trailing)
    }
}

/// The least the island shows: a mayday, else the first call, and whether it is old.
private struct Sign: View {
    let card: LockedCard
    let isOld: Bool

    var body: some View {
        if let alarm = card.alarm {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(alarm.isDrill ? Color.drill : .emergency)
                .accessibilityLabel(alarm.words)
        } else {
            let call = card.calls.first
            Image(systemName: isOld ? "clock.badge.exclamationmark" : "flame.fill")
                .foregroundStyle(isOld ? Color.stale : call?.isEmergency == true ? .emergency : .white)
                .accessibilityLabel(isOld ? "\(call?.type ?? ""), old" : call?.type ?? "")
        }
    }
}

/// The app's colours (App/Screens/Parts.swift), as on its dark screens.
private extension Color {
    static let emergency = Color(red: 0.93, green: 0.39, blue: 0.46)
    static let critical = Color(red: 0.72, green: 0.05, blue: 0.16)
    static let stale = Color(red: 0.94, green: 0.69, blue: 0.24)
    static let drill = Color(red: 0.16, green: 0.32, blue: 0.62)
}
