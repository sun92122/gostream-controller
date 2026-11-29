import SwiftUI

@main
struct GostreamControllerApp: App {
    @State private var store = SwitcherStore()

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .preferredColorScheme(.dark)
                .environment(\.resolvedLanguage, store.resolvedLanguage)
        }
    }
}
