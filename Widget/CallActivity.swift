import ActivityKit
import SizeUpLock
import SwiftUI
import WidgetKit

@main
struct SizeupWidgets: WidgetBundle {
    var body: some Widget {
        CallActivity()
        HomeCalls()
    }
}

/// A call on the lock screen and in the Dynamic Island. It reads nothing itself: the app hands it everything.
struct CallActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallAttributes.self) { context in
            LockScreenCard(call: context.state, isOld: context.isStale)
                .widgetURL(LockedCall.link(to: context.attributes.call))
        } dynamicIsland: { context in
            let call = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(call.type).font(.headline).foregroundStyle(call.isEmergency ? Color.emergency : .white).lineLimit(2)
                }
                DynamicIslandExpandedRegion(.trailing) { Running(since: call.opened).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let alarm = call.alarm { AlarmLine(alarm: alarm) }
                        if !call.address.isEmpty { Text(call.address).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.7) }
                        Footer(call: call, isOld: context.isStale)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Sign(call: call, isOld: context.isStale)
            } compactTrailing: {
                Running(since: call.opened).frame(maxWidth: 52)
            } minimal: {
                Sign(call: call, isOld: context.isStale)
            }
            .widgetURL(LockedCall.link(to: context.attributes.call))
        }
    }
}

/// At most 160 points high: a mayday, the type and running time, the address, the answers and the age.
private struct LockScreenCard: View {
    let call: LockedCall
    let isOld: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let alarm = call.alarm { AlarmLine(alarm: alarm).padding(.bottom, 2) }
            HStack(alignment: .firstTextBaseline) {
                Text(call.type).font(.headline).foregroundStyle(call.isEmergency ? Color.emergency : .white).lineLimit(1)
                Spacer()
                Running(since: call.opened).font(.title3.bold())
            }
            if !call.address.isEmpty { Text(call.address).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.6) }
            Footer(call: call, isOld: isOld).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        // Black by day and by night: the same words read the same, and red on it stays red.
        .foregroundStyle(.white)
        .activityBackgroundTint(.black.opacity(0.85))
        .activitySystemActionForegroundColor(.white)
        // (more would push the address off the card)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

private struct AlarmLine: View {
    let alarm: LockedCall.Alarm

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
    let isOld: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text([call.answer, call.coming.map { "\($0) coming" }].compactMap(\.self).joined(separator: " · "))
                .font(.subheadline.bold()).lineLimit(2)
            Spacer()
            // (the app isn't reading the hub: a mayday or the close of the call would not show here)
            Text(isOld ? "Tap to update · as of \(clock)" : "as of \(clock)")
                .font(.subheadline.bold()).monospacedDigit().lineLimit(1)
                .foregroundStyle(isOld ? .black : .white.opacity(0.75))
                .padding(.horizontal, isOld ? 6 : 0)
                .background(isOld ? Color.stale : .clear, in: .rect(cornerRadius: 4))
                .layoutPriority(1)
        }
    }

    /// 24-hour, as it is said on the radio.
    private var clock: String {
        Date(timeIntervalSince1970: call.asOf).formatted(Date.VerbatimFormatStyle(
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

/// The least the island shows: a mayday, else the call, and whether it is old.
private struct Sign: View {
    let call: LockedCall
    let isOld: Bool

    var body: some View {
        if let alarm = call.alarm {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(alarm.isDrill ? Color.drill : .emergency)
                .accessibilityLabel(alarm.words)
        } else {
            Image(systemName: isOld ? "clock.badge.exclamationmark" : "flame.fill")
                .foregroundStyle(isOld ? Color.stale : call.isEmergency ? .emergency : .white)
                .accessibilityLabel(isOld ? "\(call.type), old" : call.type)
        }
    }
}

/// The app's colours (App/Screens/Parts.swift), as on its dark screens.
extension Color {
    static let emergency = Color(red: 0.93, green: 0.39, blue: 0.46)
    static let critical = Color(red: 0.72, green: 0.05, blue: 0.16)
    static let stale = Color(red: 0.94, green: 0.69, blue: 0.24)
    static let drill = Color(red: 0.16, green: 0.32, blue: 0.62)
}
