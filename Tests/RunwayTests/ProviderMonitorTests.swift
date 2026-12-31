import Foundation
import XCTest
@testable import Runway

@MainActor
final class ProviderMonitorTests: XCTestCase {
    private let suite = "RunwayTests.\(UUID())"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testHiddenAndSleepingProvidersStayIdleUntilEnabledAndAwake() async {
        let provider = StubProvider()
        let monitor = ProviderMonitor(provider: provider, defaults: defaults)
        monitor.configure(visible: false, interval: 60, paused: false)
        monitor.refresh(force: true)
        XCTAssertNil(monitor.request)
        monitor.configure(visible: true, interval: 60, paused: true)
        monitor.refresh()
        XCTAssertNil(monitor.request)
        monitor.configure(visible: true, interval: 60, paused: false)
        await monitor.request?.value
        XCTAssertEqual(provider.calls, 1)
        monitor.configure(visible: false, interval: 60, paused: false)
        XCTAssertEqual(monitor.state, .loading)
        XCTAssertNil(monitor.updatedAt)
    }

    func testSlowRequestDoesNotBlockOtherProvidersOrAllowDuplicates() async {
        let slow = StubProvider("slow")
        let fast = StubProvider("fast")
        let hidden = StubProvider("hidden")
        let settings = AppSettings(defaults: defaults)
        settings.setVisible(hidden, false)
        let store = UsageStore(providers: [slow, fast, hidden], settings: settings, defaults: defaults)
        let gate = slow.hold()
        store.start()
        await fulfillment(of: [gate], timeout: 2)
        await store.visible.last?.request?.value
        store.refresh(force: true)
        await store.visible.last?.request?.value
        XCTAssertEqual(slow.calls, 1)
        XCTAssertEqual(fast.calls, 2)
        XCTAssertEqual(hidden.calls, 0)
        slow.release()
        await store.visible.first?.request?.value
        XCTAssertEqual(store.visible.first?.state, .loaded(slow.usage))
    }

    func testEnablingProviderFetchesImmediatelyAndIntervalChangesApplyLive() async {
        let provider = StubProvider()
        let settings = AppSettings(defaults: defaults)
        settings.setVisible(provider, false)
        let store = UsageStore(providers: [provider], settings: settings, defaults: defaults)
        store.start()
        XCTAssertTrue(store.visible.isEmpty)
        let gate = provider.hold()
        settings.setVisible(provider, true)
        await fulfillment(of: [gate], timeout: 2)
        settings.refreshIntervalMinutes = 10
        provider.release()
        await store.visible.first?.request?.value
        XCTAssertEqual(store.visible.first?.delay, 600)
        XCTAssertEqual(provider.calls, 1)
    }

    func testBackoffAndThrottleAreBypassedByManualRefreshAndResetOnSuccess() async {
        let provider = StubProvider()
        provider.error = URLError(.timedOut)
        let monitor = ProviderMonitor(provider: provider, defaults: defaults)
        monitor.configure(visible: true, interval: 60, paused: false)
        await monitor.request?.value
        for delay in [120, 240, 480, 960, 1800, 1800] {
            XCTAssertEqual(monitor.delay, Double(delay))
            monitor.refresh()
            XCTAssertNil(monitor.request)
            monitor.refresh(force: true)
            await monitor.request?.value
        }
        monitor.configure(visible: true, interval: 3600, paused: false)
        XCTAssertEqual(monitor.delay, 3600)
        monitor.configure(visible: true, interval: 60, paused: false)
        provider.error = nil
        monitor.refresh(force: true)
        await monitor.request?.value
        XCTAssertEqual(monitor.delay, 60)
        XCTAssertEqual(monitor.state, .loaded(provider.usage))
        monitor.refresh()
        XCTAssertNil(monitor.request)
    }

    func testSnapshotShownBeforeNetworkAndReplacedByLiveData() async throws {
        let provider = StubProvider()
        let original = await populate(provider)
        let data = try XCTUnwrap(defaults.data(forKey: "usageSnapshot.stub"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("test-credential"))
        let restarted = ProviderMonitor(provider: provider, defaults: defaults)
        let gate = provider.hold()
        restarted.configure(visible: true, interval: 60, paused: false)
        await fulfillment(of: [gate], timeout: 2)
        XCTAssertTrue(restarted.showingSnapshot)
        XCTAssertEqual(restarted.updatedAt, original.updatedAt)
        XCTAssertEqual(restarted.state, .loaded(provider.usage))
        provider.usage = ProviderUsage(weekly: UsageWindow(usedPercent: 50, resetsAt: nil))
        provider.release()
        await restarted.request?.value
        XCTAssertFalse(restarted.showingSnapshot)
        XCTAssertEqual(restarted.state, .loaded(provider.usage))
    }

    func testAccountChangeOrElapsedResetDiscardsSnapshot() async {
        for switched in [true, false] {
            let provider = StubProvider()
            if !switched {
                provider.usage = ProviderUsage(weekly: UsageWindow(usedPercent: 100, resetsAt: .distantPast))
            }
            _ = await populate(provider)
            if switched { provider.account = "another" }
            let restarted = ProviderMonitor(provider: provider, defaults: defaults)
            let gate = provider.hold()
            restarted.configure(visible: true, interval: 60, paused: false)
            await fulfillment(of: [gate], timeout: 2)
            XCTAssertEqual(restarted.state, .loading)
            XCTAssertNil(defaults.data(forKey: "usageSnapshot.stub"))
            provider.release()
            await restarted.request?.value
        }
    }

    func testSignOutClearsSavedUsageAndHiddenResultsAreDiscarded() async {
        let provider = StubProvider()
        let monitor = await populate(provider)
        provider.error = ProviderError.notSignedIn(cli: "stub")
        monitor.refresh(force: true)
        await monitor.request?.value
        XCTAssertNil(defaults.data(forKey: "usageSnapshot.stub"))
        provider.error = nil
        let gate = provider.hold()
        monitor.refresh(force: true)
        await fulfillment(of: [gate], timeout: 2)
        monitor.configure(visible: false, interval: 60, paused: false)
        provider.release()
        await monitor.request?.value
        XCTAssertNil(defaults.data(forKey: "usageSnapshot.stub"))
        XCTAssertEqual(monitor.state, .loading)
    }

    private func populate(_ provider: StubProvider) async -> ProviderMonitor {
        let monitor = ProviderMonitor(provider: provider, defaults: defaults)
        monitor.configure(visible: true, interval: 60, paused: false)
        await monitor.request?.value
        return monitor
    }
}

@MainActor
private final class StubProvider: UsageProvider {
    let id: String
    let displayName = "Stub"
    let shortCode = "ST"
    let logoResource = "stub"
    var usage = ProviderUsage(fiveHour: UsageWindow(usedPercent: 10, resetsAt: nil))
    var account = "first"
    var calls = 0
    var error: Error?
    private var gate: XCTestExpectation?
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ id: String = "stub") { self.id = id }

    func hold() -> XCTestExpectation {
        let gate = XCTestExpectation(description: "Credential identified")
        self.gate = gate
        return gate
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }

    func fetchUsage(onCredential: CredentialHandler) async throws -> ProviderUsage {
        calls += 1
        await onCredential(UsageIdentity(token: "test-credential", accountID: account))
        if let gate {
            self.gate = nil
            await withCheckedContinuation {
                continuation = $0
                gate.fulfill()
            }
        }
        if let error { throw error }
        return usage
    }
}
