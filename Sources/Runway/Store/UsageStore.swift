import AppKit
import Observation

@MainActor
@Observable
final class UsageStore {
    static let shared = UsageStore(settings: .shared)

    private let monitors: [ProviderMonitor]
    private let settings: AppSettings
    private var screensAsleep = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(providers: [any UsageProvider] = ProviderRegistry.all,
         settings: AppSettings, defaults: UserDefaults = .standard) {
        self.settings = settings
        monitors = providers.map { ProviderMonitor(provider: $0, defaults: defaults) }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
    }

    var visible: [ProviderMonitor] {
        monitors.filter { settings.isVisible($0.provider) }
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.screensAsleep = name == NSWorkspace.screensDidSleepNotification
                    self?.configure()
                }
            })
        }
        observeSettings()
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.hiddenProviderIDs
            _ = settings.refreshIntervalMinutes
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSettings() }
        }
        configure()
    }

    private func configure() {
        for monitor in monitors {
            monitor.configure(visible: settings.isVisible(monitor.provider),
                              interval: TimeInterval(settings.refreshIntervalMinutes * 60),
                              paused: screensAsleep)
        }
    }

    func refresh(force: Bool = false) {
        for monitor in visible { monitor.refresh(force: force) }
    }
}
