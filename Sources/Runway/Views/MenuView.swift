import SwiftUI

struct MenuView: View {
    let store: UsageStore
    private let settings = AppSettings.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Runway").font(.headline)
                Spacer(minLength: 8)
                Button { openSettings() } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 16, height: 16)
                }
                .help("Settings")
                .keyboardShortcut(",", modifiers: .command)
                Button {
                    store.refresh(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 16, height: 16)
                }
                .disabled(store.visible.allSatisfy { $0.request != nil })
                .help("Refresh now")
                .keyboardShortcut("r", modifiers: .command)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)

            if store.visible.isEmpty {
                Text("All providers hidden — enable them in Settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(store.visible) { monitor in
                    ProviderCardView(provider: monitor.provider,
                                     state: monitor.state,
                                     savedAt: monitor.showingSnapshot ? monitor.updatedAt : nil,
                                     showResetCountdown: settings.showResetCountdown)
                }
            }

            Divider()

            HStack(alignment: .firstTextBaseline) {
                Text(footerText)
                Spacer(minLength: 8)
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("Quit Runway")
                    .keyboardShortcut("q", modifiers: .command)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 320)
        .onAppear { store.refresh() }
    }

    private func openSettings() {
        openWindow(id: SettingsWindow.id)
        NSApp.activate()
    }

    private var footerText: String {
        guard let updated = store.visible.compactMap({ $0.showingSnapshot ? nil : $0.updatedAt }).max() else {
            return store.visible.contains { $0.request != nil } ? "Updating…" : ""
        }
        return "Last update \(updated.formatted(date: .omitted, time: .shortened))"
    }
}
