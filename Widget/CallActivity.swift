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

/// The open calls on the lock screen and in the Dynamic Island. It reads nothing itself: the app hands it everything.
struct CallActivity: Widget {
    /// What keeps words clear of the open island's round corners.
    private static let corner: CGFloat = 10

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CallAttributes.self) { context in
            let card = context.state.naming(context.attributes.call)
            LockScreenCard(card: card, isOld: context.isStale)
                .widgetURL(card.isBareTest ? LockedCall.listLink : LockedCall.link(to: card.calls.first?.id ?? ""))
        } dynamicIsland: { context in
            let card = context.state.naming(context.attributes.call)
            let call = card.calls.first
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    // (a test with no call says so below, once)
                    if !card.isBareTest {
                        let type = Text(call?.type ?? "").foregroundStyle(call?.isEmergency == true ? Color.emergency : .white)
                        // (on one line, a little smaller if that does it, before it is broken in two)
                        ViewThatFits(in: .horizontal) {
                            type.font(.headline).fixedSize()
                            type.font(.subheadline.bold()).fixedSize()
                            type.font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                        }
                        .padding(.leading, Self.corner)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if !card.isBareTest, let call { Running(since: call.opened).font(.headline).padding(.trailing, Self.corner) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let alarm = card.alarm { AlarmLine(alarm: alarm) }
                        if card.isBareTest {
                            TestWords(card: card, isOld: context.isStale)
                        } else {
                            if let call, !call.address.isEmpty { Text(call.address).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.7) }
                            if card.open > 1 { Text("\(card.open) calls open").font(.subheadline.bold()) }
                            if let call { Footer(card: card, call: call, isOld: context.isStale) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Self.corner).padding(.bottom, 4)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Sign(card: card, isOld: context.isStale)
                    if card.open > 1 { Text("\(card.open)").font(.headline).accessibilityLabel("\(card.open) calls open") }
                }
            } compactTrailing: {
                // (the mayday has the other side: the test is still said)
                if card.isTest, card.alarm != nil {
                    Text("TEST").font(.caption.bold())
                } else if let call { Running(since: call.opened).frame(maxWidth: 52) }
            } minimal: {
                Sign(card: card, isOld: context.isStale)
            }
            .widgetURL(card.isBareTest ? LockedCall.listLink : LockedCall.link(to: call?.id ?? ""))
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
            if card.isBareTest {
                TestWords(card: card, isOld: isOld)
            } else if card.isSingle, let call = card.calls.first {
                One(card: card, call: call, isOld: isOld)
            } else {
                ForEach(card.calls, id: \.id) { call in
                    if call.id != card.calls.first?.id { Rectangle().fill(.white.opacity(0.35)).frame(height: 1).padding(.vertical, 3) }
                    Row(card: card, call: call)
                }
                HStack(alignment: .firstTextBaseline) {
                    if let more = card.moreWords {
                        Link(destination: LockedCall.listLink) { Text(more).font(.subheadline.bold()) }
                    }
                    Spacer()
                    AsOf(asOf: card.asOf, isOld: isOld, isTest: card.isTest)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, card.isSingle ? 12 : 8)
        // Black by day and by night: the same words read the same, and red on it stays red.
        .foregroundStyle(.white)
        .activityBackgroundTint(.black.opacity(0.85))
        .activitySystemActionForegroundColor(.white)
        // (more would push an address off the card)
        .dynamicTypeSize(...(card.isSingle ? DynamicTypeSize.xxLarge : .large))
    }
}

/// The hub's test of the card: it says so first, in place of everything a call would say.
private struct TestWords: View {
    let card: LockedCard
    let isOld: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("TEST · not a call").font(.title2.bold())
            if isOld {
                Text("Out of date. Open Sizeup.").font(.headline).foregroundStyle(.black)
                    .padding(.horizontal, 6).background(Color.stale, in: .rect(cornerRadius: 4))
            } else {
                // (a mayday over a test is no test)
                Text(card.alarm == nil ? "Lock screen card" : "The alert above still stands").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct One: View {
    let card: LockedCard
    let call: LockedCall
    let isOld: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            TypeLine(call: call).font(.headline)
            Spacer()
            Running(since: call.opened).font(.title3.bold())
        }
        // (one line of the address with the rigs under it: the card has only so much height)
        if !call.address.isEmpty { Text(call.address).font(.title2.bold()).lineLimit(call.rigs == nil ? 2 : 1).minimumScaleFactor(0.6) }
        // (a mayday, the rigs and the out-of-date words are more than the card holds: old rigs go first)
        if let rigs = call.rigs, !rigs.isEmpty, card.alarm == nil || !isOld { Text(rigs).font(.subheadline.bold()).lineLimit(1) }
        Footer(card: card, call: call, isOld: isOld).padding(.top, 4)
    }
}

/// One of two calls. A tap on it opens it.
private struct Row: View {
    let card: LockedCard
    let call: LockedCall

    private var isTight: Bool { card.isTight }
    private var answers: String { card.answers(call) }

    var body: some View {
        Link(destination: LockedCall.link(to: call.id) ?? LockedCall.listLink) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TypeLine(call: call).font(.subheadline.bold())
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
    let card: LockedCard
    let call: LockedCall
    let isOld: Bool

    var body: some View {
        // The answers keep to one line: where the age doesn't fit beside them, it goes below.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                answers.fixedSize()
                Spacer()
                age
            }
            VStack(alignment: .leading, spacing: 2) {
                answers
                age
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var answers: some View { Text(card.answers(call)).font(.subheadline.bold()).lineLimit(1) }
    private var age: some View { AsOf(asOf: card.asOf, isOld: isOld, isTest: card.isTest) }
}

/// A call's type, cut short where it must be; a test's "TEST" never is.
private struct TypeLine: View {
    let call: LockedCall

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if call.isTest { Text("TEST ·").fixedSize() }
            Text(call.plainType).lineLimit(1)
        }
        .foregroundStyle(call.isEmergency ? Color.emergency : .white)
    }
}

private struct AsOf: View {
    let asOf: Double
    let isOld: Bool
    var isTest = false

    var body: some View {
        // (the app isn't reading the hub: a mayday, a new call or a close would not show here)
        Text(isOld ? isTest ? "Out of date. Open Sizeup." : "Tap to update · as of \(clock)" : "as of \(clock)")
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
        // (0: not known when, and no time is better than a made-up one)
        if since > 0 {
            // (iOS keeps a Live Activity for 8 hours)
            Text(timerInterval: start...start.addingTimeInterval(8 * 3600), countsDown: false)
                .monospacedDigit().multilineTextAlignment(.trailing)
        }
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
        } else if card.isTest {
            Text("TEST").font(.system(size: 11, weight: .heavy)).foregroundStyle(isOld ? Color.stale : .white)
                .accessibilityLabel(isOld ? "Test card, out of date" : "Test card")
        } else {
            let call = card.calls.first
            Image(systemName: isOld ? "clock.badge.exclamationmark" : "flame.fill")
                .foregroundStyle(isOld ? Color.stale : call?.isEmergency == true ? .emergency : .white)
                .accessibilityLabel(isOld ? "\(call?.type ?? ""), old" : call?.type ?? "")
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
