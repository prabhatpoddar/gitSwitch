import SwiftUI

/// Entry point for the GitSwitcher macOS menu bar application.
@main
struct GitSwitcherApp: App {
    @State private var store: ProfileStore

    init() {
        let initialStore = ProfileStore()
        _store = State(initialValue: initialStore)
        Task { @MainActor in
            await initialStore.bootstrap()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(store: store)
        } label: {
            Image(nsImage: MenuBarIcon.makeTemplateImage())
                .accessibilityLabel("GitSwitcher")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(store: store)
        }
    }
}
