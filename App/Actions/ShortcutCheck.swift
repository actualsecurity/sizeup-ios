#if DEBUG
import AppIntents
import SwiftUI

/// For the screen tests: a button for each shortcut that runs its `perform()` here in the app, as Shortcuts would, and
/// shows what it said. Only with `SIZEUP_SHORTCUT_CHECK` set, and never in a build for a phone's owner.
struct ShortcutCheck: ViewModifier {
    @State private var said = ""
    private static let isOn = ProcessInfo.processInfo.environment["SIZEUP_SHORTCUT_CHECK"] != nil

    func body(content: Content) -> some View {
        if Self.isOn {
            content.safeAreaInset(edge: .top, spacing: 0) {
                VStack {
                    HStack {
                        button("newest") { words(try await NewestCallIntent().perform()) }
                        button("open?") {
                            let result = try await IsThereAnOpenCallIntent().perform()
                            return "\(result.value == true ? "[true]" : "[false]") \(words(result))"
                        }
                        button("on") { words(try await OnDutyIntent().perform()) }
                        button("off") { words(try await OffDutyIntent().perform()) }
                        button("coming") { words(try await ComingIntent().perform()) }
                    }
                    Text(said).accessibilityIdentifier("shortcut-said")
                }
                .background(.background)
            }
        } else {
            content
        }
    }

    private func button(_ name: String, _ run: @escaping @MainActor () async throws -> String) -> some View {
        Button("run \(name)") {
            said = ""
            Task {
                do { said = try await run() }
                catch let error as any CustomLocalizedStringResourceConvertible { said = "Stopped: \(String(localized: error.localizedStringResource))" }
                catch { said = "Failed: \(error)" }
            }
        }
    }

    /// The dialog's words: a result doesn't give them out, so they are looked for inside it. (What holds them is iOS's
    /// own string, read by a method that isn't Swift's to see.)
    private func words(_ result: Any, depth: Int = 0) -> String {
        let read = NSSelectorFromString("localizedStringForLocaleIdentifier:")
        if let text = result as? NSObject, text.responds(to: read) { return text.perform(read, with: "en_US")?.takeUnretainedValue() as? String ?? "" }
        guard depth < 8 else { return "" }
        return Mirror(reflecting: result).children.lazy.map { words($0.value, depth: depth + 1) }.first { !$0.isEmpty } ?? ""
    }
}
#endif
