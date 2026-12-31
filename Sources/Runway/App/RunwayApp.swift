import SwiftUI

@main
struct RunwayApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let store = UsageStore.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView(store: store)
        } label: {
            Image(nsImage: MenuBarLabel.image(tokens: menuBarTokens))
        }
        .menuBarExtraStyle(.window)

        Window("Runway Settings", id: SettingsWindow.id) {
            SettingsView()
        }
        .windowResizability(.contentSize)
    }

    private var menuBarTokens: [MenuBarLabel.Token] {
        store.visible.map { monitor in
            let usage: ProviderUsage?
            if case let .loaded(value) = monitor.state { usage = value } else { usage = nil }
            return MenuBarLabel.Token(
                text: MenuBarLabel.tokenText(shortCode: monitor.provider.shortCode, usage: usage),
                locked: usage?.isBlocked ?? false)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        UsageStore.shared.start()
    }
}
