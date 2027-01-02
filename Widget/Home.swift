import SizeUpLock
import SwiftUI
import WidgetKit

/// The open calls on the Home Screen. It can be behind, and says from when it is; it never stands in for the alert.
struct HomeCalls: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "calls", provider: Provider()) { entry in
            HomeCard(glance: entry.glance, now: entry.date.timeIntervalSince1970)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Calls")
        .description("The open call, or who is on duty. Alerts still tell you of new calls.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct Entry: TimelineEntry {
    let date: Date
    let glance: Glance?
}

/// Reads the app's copy. The app says when there is a new one.
private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, glance: nil) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now, glance: GlanceStore.shared?.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let glance = GlanceStore.shared?.read(), now = Date.now.timeIntervalSince1970
        let moments = glance?.moments(after: now) ?? [now]
        completion(Timeline(entries: moments.map { Entry(date: Date(timeIntervalSince1970: $0), glance: glance) }, policy: .never))
    }
}

private struct HomeCard: View {
    @Environment(\.widgetFamily) private var family
    let glance: Glance?
    let now: Double

    private var isSmall: Bool { family == .systemSmall }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let glance, glance.age(at: now) != .gone {
                if let alarm = glance.alarm { AlarmStrip(alarm: alarm, isSmall: isSmall) }
                if let call = glance.calls.first { CallPart(call: call, glance: glance, isOld: glance.age(at: now) == .old, isSmall: isSmall) }
                else { DutyPart(glance: glance, now: now, isSmall: isSmall) }
                Spacer(minLength: 0)
                // (with no call, the time is said beside that)
                if !glance.calls.isEmpty || glance.age(at: now) != .fresh { Age(asOf: glance.asOf, isOld: glance.age(at: now) == .old, now: now) }
            } else {
                Text("Open to update").font(.headline)
                Spacer(minLength: 0)
                if let glance { Age(asOf: glance.asOf, isOld: false, now: now) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(glance.flatMap { $0.age(at: now) == .gone ? nil : $0.calls.first }.flatMap { LockedCall.link(to: $0.id) })
        // (more would push the address off)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

private struct CallPart: View {
    let call: Glance.Call
    let glance: Glance
    let isOld: Bool
    let isSmall: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(call.type).font(.headline).foregroundStyle(call.isEmergency ? Color.emergency : .primary).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            // (a running time only while the call is known to be open)
            if !isOld, call.opened > 0 {
                Text(Date(timeIntervalSince1970: call.opened), style: .timer).font(.subheadline.bold()).monospacedDigit()
                    .multilineTextAlignment(.trailing).frame(maxWidth: isSmall ? 44 : 60, alignment: .trailing).minimumScaleFactor(0.6)
            }
        }
        if !call.address.isEmpty {
            Text(call.address).font(isSmall ? .headline.bold() : .title3.bold()).lineLimit(isSmall && glance.alarm != nil ? 2 : 3).minimumScaleFactor(0.7)
        }
        if !isSmall {
            if let hazard = call.hazard {
                Label(hazard, systemImage: "exclamationmark.triangle.fill").font(.subheadline.bold()).foregroundStyle(Color.emergency).lineLimit(1)
                    .privacySensitive(Glance.hidesWithLockedAccessOff)
            }
            let coming = [call.units.joined(separator: ", "), call.coming.map { "\($0) coming" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            if !coming.isEmpty { Text(coming).font(.subheadline).lineLimit(1).minimumScaleFactor(0.7).privacySensitive(Glance.hidesWithLockedAccessOff) }
            if glance.calls.count > 1, glance.alarm == nil || call.hazard == nil {
                let next = glance.calls[1]
                if let link = LockedCall.link(to: next.id) {
                    Link(destination: link) {
                        Text([next.type, next.address, glance.more > 0 ? "+\(glance.more) more" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote.bold()).foregroundStyle(next.isEmergency ? Color.emergency : .secondary).lineLimit(1)
                    }
                }
            }
        } else if glance.calls.count + glance.more > 1 {
            Text("+\(glance.calls.count + glance.more - 1) more").font(.footnote.bold()).foregroundStyle(.secondary)
        }
    }
}

/// With no open call: who is on duty, and the person's own.
private struct DutyPart: View {
    let glance: Glance
    let now: Double
    let isSmall: Bool

    var body: some View {
        // (old: it is not said that there is none)
        Text(glance.age(at: now) == .fresh ? "No open calls at \(clock(glance.asOf))" : "Open to update")
            .font(.headline).lineLimit(isSmall ? 2 : 1).minimumScaleFactor(0.8)
        if let mine = glance.mine {
            Text(mine.isUnsent ? "Your duty change isn't sent" : !mine.isOn(at: now) ? "You: off duty"
                 : (mine.until.map { "You: on duty to \(clock($0))" } ?? "You: on duty") + (mine.place.map { " · \($0)" } ?? ""))
                .font(.subheadline.bold()).foregroundStyle(mine.isUnsent ? Color.emergency : .primary).lineLimit(2)
        }
        if let duty = glance.duty?.filter({ $0.until.map { $0 > now } ?? true }) {
            Text(duty.isEmpty ? "Nobody on duty" : "\(duty.count) on duty").font(.subheadline)
            if !isSmall && !duty.isEmpty { Text(duty.map(\.name).joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary).lineLimit(2).privacySensitive(Glance.hidesWithLockedAccessOff) }
        }
    }
}

private struct AlarmStrip: View {
    let alarm: LockedCard.Alarm
    let isSmall: Bool

    var body: some View {
        HStack(spacing: 4) {
            // (the small one has no room for both the sign and the channel)
            if !isSmall { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
            Text(alarm.isDrill ? "DRILL · \(alarm.words)" : alarm.words)
        }
            .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alarm.isDrill ? Color.drill : .critical, in: .rect(cornerRadius: 6))
    }
}

/// From when it is. Old says to open the app.
private struct Age: View {
    let asOf: Double
    let isOld: Bool
    let now: Double

    var body: some View {
        Text(isOld ? "Open to update · \(clock(asOf))" : "as of \(clock(asOf))")
            .font(.caption.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(isOld ? Color.black : .secondary)
            .padding(.horizontal, isOld ? 5 : 0)
            .background(isOld ? Color.stale : .clear, in: .rect(cornerRadius: 4))
    }
}

/// 24-hour, as it is said on the radio; with the day when it isn't today's.
private func clock(_ time: Double) -> String {
    let date = Date(timeIntervalSince1970: time)
    let hour = date.formatted(Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current, calendar: .init(identifier: .gregorian)))
    return Calendar.current.isDateInToday(date) ? hour : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(hour)"
}
