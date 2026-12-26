import SizeUpKit
import SwiftUI

/// Acts on what was picked in the icon's menu, once it is known who is signed in.
struct IconMenuPicks: ViewModifier {
    let actions: QuickActions
    @Environment(Account.self) private var account
    @Environment(Route.self) private var route
    @State private var said: Said?

    private var next: QuickAction? { account.state == .unknown ? nil : IconMenu.shared.picked }

    func body(content: Content) -> some View {
        content
            .onChange(of: next, initial: true) { _, action in
                guard let action else { return }
                IconMenu.shared.picked = nil
                (said, route.sheet) = (nil, nil)                 // (nothing over the answer)
                Task {
                    let done = await actions.run(action)
                    if case .newest(let call) = done { route.go(toCall: call.id) }
                    said = Said(done)
                }
            }
            .alert(said?.title ?? "", isPresented: .init { said != nil } set: { if !$0 { said = nil } }, presenting: said) { _ in
                Button("OK") {}
            } message: { Text($0.detail) }
    }
}
