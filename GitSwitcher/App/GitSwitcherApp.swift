import AppKit
import SwiftUI

/// Ensures only a single menu bar instance of GitSwitcher runs at a time.
@MainActor
final class SingleInstanceAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Allow XCTest host launches while tests are running.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        guard let bundleIdentifier = Bundle.main.bundleIdentifier else {
            return
        }

        let currentPID = ProcessInfo.processInfo.processIdentifier
        let existingInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0.processIdentifier != currentPID }

        if let existing = existingInstances.first {
            existing.activate()
            NSApp.terminate(nil)
        }
    }
}

/// Entry point for the GitSwitcher macOS menu bar application.
@main
struct GitSwitcherApp: App {
    @NSApplicationDelegateAdaptor(SingleInstanceAppDelegate.self) private var appDelegate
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
