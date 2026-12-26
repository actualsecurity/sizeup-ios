import SizeUpKit
import SwiftUI
import UIKit

/// The menu that a press and hold on the app's icon opens.
@Observable @MainActor
final class IconMenu {
    static let shared = IconMenu()
    /// Picked there, and not acted on yet.
    var picked: QuickAction?

    fileprivate func pick(_ item: UIApplicationShortcutItem) -> Bool {
        picked = QuickAction(rawValue: item.type)
        return picked != nil
    }

    /// `onDuty` is nil while there is no duty to offer.
    static func offer(onDuty: Bool?) {
        let duty: QuickAction? = onDuty.map { $0 ? .offDuty : .onDuty }
        UIApplication.shared.shortcutItems = ([.newestCall, duty] as [QuickAction?]).compactMap(\.self).map {
            UIApplicationShortcutItem(type: $0.rawValue, localizedTitle: $0.title, localizedSubtitle: nil, icon: .init(systemImageName: $0.symbol))
        }
    }

    static func clear() { UIApplication.shared.shortcutItems = [] }

    /// iOS tells a scene of a pick, not SwiftUI.
    final class Scene: NSObject, UIWindowSceneDelegate {
        /// The pick that started the app.
        func scene(_: UIScene, willConnectTo _: UISceneSession, options: UIScene.ConnectionOptions) {
            if let item = options.shortcutItem { _ = IconMenu.shared.pick(item) }
        }

        func windowScene(_: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
            IconMenu.shared.pick(item)
        }
    }
}

extension AlertAddress {
    func application(_: UIApplication, configurationForConnecting session: UISceneSession, options _: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = IconMenu.Scene.self
        return configuration
    }
}

private extension QuickAction {
    var title: String {
        switch self {
        case .newestCall: "Newest call"
        case .onDuty: "On duty"
        case .offDuty: "Off duty"
        }
    }

    var symbol: String {
        switch self {
        case .newestCall: "flame.fill"
        case .onDuty: "person.fill.checkmark"
        case .offDuty: "person.fill.xmark"
        }
    }
}
