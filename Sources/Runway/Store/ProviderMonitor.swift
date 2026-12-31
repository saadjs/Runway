import Foundation
import Observation

@MainActor
@Observable
final class ProviderMonitor: Identifiable {
    let provider: any UsageProvider
    nonisolated var id: String { provider.id }
    private(set) var state: ProviderState = .loading
    private(set) var updatedAt: Date?
    private(set) var showingSnapshot = false
    private(set) var request: Task<Void, Never>?

    private let defaults: UserDefaults
    private var snapshotKey: String { "usageSnapshot.\(id)" }
    private var identity: UsageIdentity?
    private var visible = false
    private var paused = false
    private var interval: TimeInterval = 300
    private var lastAttempt: Date?
    private var failures = 0
    private var discardRequest = false
    @ObservationIgnored private var timer: Timer?

    init(provider: any UsageProvider, defaults: UserDefaults) {
        self.provider = provider
        self.defaults = defaults
    }

    func configure(visible: Bool, interval: TimeInterval, paused: Bool) {
        self.visible = visible
        self.interval = interval
        self.paused = paused
        if !visible {
            discardRequest = request != nil
            clearDisplay()
            lastAttempt = nil
            failures = 0
        }
        schedule()
    }

    /// Retry up to 30 minutes apart, without shortening longer user-selected intervals.
    var delay: TimeInterval {
        max(interval, min(interval * Double(1 << min(failures, 5)), 1800))
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard visible, !paused, request == nil else { return }
        let remaining = delay + (lastAttempt?.timeIntervalSinceNow ?? -delay)
        guard remaining > 0 else {
            refresh()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.schedule() }
        }
        timer?.tolerance = min(remaining * 0.1, 30)
    }

    func refresh(force: Bool = false) {
        guard visible, !paused, request == nil else { return }
        if !force, let lastAttempt, -lastAttempt.timeIntervalSinceNow < (failures == 0 ? 30 : delay) {
            return
        }
        timer?.invalidate()
        // Let in-flight token rotations finish even if the provider is hidden meanwhile.
        request = Task {
            defer {
                discardRequest = false
                request = nil
                schedule()
            }
            do {
                let usage = try await provider.fetchUsage { [weak self] identity in
                    await self?.identify(identity)
                }
                guard !discardRequest else { return }
                let now = Date()
                lastAttempt = now
                failures = 0
                updatedAt = now
                showingSnapshot = false
                if state != .loaded(usage) { state = .loaded(usage) }
                if let identity {
                    let snapshot = Snapshot(identity: identity, usage: usage, date: now)
                    defaults.set(try? JSONEncoder().encode(snapshot), forKey: snapshotKey)
                }
            } catch {
                guard !discardRequest else { return }
                lastAttempt = Date()
                failures += 1
                if let error = error as? ProviderError {
                    switch error {
                    case .notSignedIn, .tokenExpired:
                        defaults.removeObject(forKey: snapshotKey)
                        identity = nil
                    case .message: break
                    }
                }
                updatedAt = nil
                showingSnapshot = false
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if state != .failed(message) { state = .failed(message) }
            }
        }
    }

    private func clearDisplay() {
        identity = nil
        state = .loading
        updatedAt = nil
        showingSnapshot = false
    }

    private func identify(_ current: UsageIdentity) {
        guard !discardRequest, current != identity else { return }
        clearDisplay()
        identity = current
        guard visible, let data = defaults.data(forKey: snapshotKey) else { return }
        guard let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
              saved.identity == current, saved.isFresh(at: Date()) else {
            defaults.removeObject(forKey: snapshotKey)
            return
        }
        state = .loaded(saved.usage)
        updatedAt = saved.date
        showingSnapshot = true
    }

    private struct Snapshot: Codable {
        let identity: UsageIdentity
        let usage: ProviderUsage
        let date: Date

        func isFresh(at now: Date) -> Bool {
            let windows = [usage.fiveHour, usage.weekly, usage.monthly] + usage.modelWeekly.map(\.window)
            return (0..<86400).contains(now.timeIntervalSince(date))
                && !windows.contains { ($0?.resetsAt ?? .distantFuture) <= now }
        }
    }
}
