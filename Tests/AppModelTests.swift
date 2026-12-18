import AppKit
import Foundation

private final class TestPreferences: AppPreferenceStorage {
    var values: [String: Any] = ["ClairRoute.autoConnect": true]
    func string(forKey key: String) -> String? { values[key] as? String }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@MainActor private final class TestStartupNetwork: StartupNetworkMonitoring {
    var isAvailable = true
    var starts = 0
    var stops = 0
    func start() { starts += 1 }
    func stop() { stops += 1 }
}

private final class ForbiddenVault: SecretVault {
    func read(_ id: UUID) throws -> Data { throw OfflineFailure("Unexpected Keychain read") }
    func write(_ data: Data, id: UUID) throws { throw OfflineFailure("Unexpected Keychain write") }
    func remove(_ id: UUID) throws { throw OfflineFailure("Unexpected Keychain removal") }
}

private struct ForbiddenSubscriptionFetcher: SubscriptionFetching {
    func fetch(_ url: URL) async throws -> SubscriptionDownload { throw OfflineFailure("Unexpected network request") }
}

private actor RefreshResults: SubscriptionFetching {
    private var calls = 0
    func fetch(_ url: URL) async throws -> SubscriptionDownload {
        calls += 1
        if calls == 1 { throw SubscriptionError.httpStatus(503) }
        let partialRule = calls == 3 ? "  - GEOIP,CN,DIRECT\n" : ""
        let yaml = """
        mixed-port: 7890
        mode: rule
        proxies:
          - {name: Example, type: ss, server: example.test, port: 443, cipher: aes-256-gcm, password: fixture-only}
        proxy-groups:
          - {name: Provider, type: select, proxies: [Example]}
        rules:
          - MATCH,Provider

        """ + partialRule
        return SubscriptionDownload(data: Data(yaml.utf8), userInfo: nil)
    }
}

/// Serves the same two nodes; `server` decides their address, like a provider rotating IPs.
private actor RotatingSubscription: SubscriptionFetching {
    private(set) var calls = 0
    var server = "198.51.100.1"
    func rotate(to value: String) { server = value }
    func fetch(_ url: URL) async throws -> SubscriptionDownload {
        calls += 1
        let yaml = """
        proxies:
          - {name: First, type: ss, server: \(server), port: 443, cipher: aes-256-gcm, password: fixture-only}
          - {name: Second, type: ss, server: \(server), port: 8443, cipher: aes-256-gcm, password: fixture-only}

        """
        return SubscriptionDownload(data: Data(yaml.utf8), userInfo: nil)
    }
}

@MainActor private final class RecordingHelper: HelperControlling {
    var onDisconnect: (() -> Void)?
    var current = ServiceStatus.idle
    var applied: [ApplyRequest] = []
    var statusReads = 0
    var stops = 0
    var heartbeats = 0
    var inspections = 0
    var failApply = false
    var failStop = false
    var failedStatusReads = 0
    var beforeApply: (() throws -> Void)?
    var beforeStatus: (() async -> Void)?
    func status() async throws -> ServiceStatus {
        statusReads += 1
        await beforeStatus?()
        if failedStatusReads > 0 { failedStatusReads -= 1; throw ClientError.unavailable }
        return current
    }
    func stop() async throws -> ServiceStatus {
        stops += 1
        if failStop { throw ClientError.rejected("Mock recovery failure") }
        current = .idle
        return current
    }
    func apply(_ request: ApplyRequest) async throws -> ServiceStatus {
        applied.append(request)
        try beforeApply?()
        if failApply { throw ClientError.rejectedWithStatus("Mock rejected configuration; previous session retained", current) }
        current = ServiceStatus(phase: .active, tunEnabled: request.tunEnabled,
                                systemProxyEnabled: request.systemProxyEnabled, coreRunning: true,
                                generation: request.generation)
        return current
    }
    func heartbeat(sessionID: UUID) async throws -> ServiceStatus { heartbeats += 1; return current }
    func connections() async throws -> [ConnectionSnapshot] { inspections += 1; return [] }
    var proxySnapshots: [ProxySnapshot] = []
    func proxies() async throws -> [ProxySnapshot] { inspections += 1; return proxySnapshots }
    private var delayInFlight = false
    func delay(node: String) async throws -> Int {
        // Mirrors HelperClient: a second concurrent test is rejected.
        guard !delayInFlight else { throw ClientError.rejected("concurrent delay test") }
        delayInFlight = true; defer { delayInFlight = false }
        inspections += 1
        try await Task.sleep(for: .milliseconds(20))
        return 42
    }
    var selections: [String] = []
    var failSelect = false
    func select(node: String) async throws -> ServiceStatus {
        if failSelect { throw ClientError.rejected("Mock selection failure") }
        selections.append(node); return current
    }
}

@MainActor private struct ModelFixture {
    let directory: URL
    let library: AppLibraryModel
    let helper: RecordingHelper
    let preferences: TestPreferences
    let network: TestStartupNetwork
    let model: AppModel

    init(directory: URL, automatic: Bool = false, preferences: TestPreferences = TestPreferences(), signed: Bool = true) throws {
        self.directory = directory
        library = AppLibraryModel(store: ProfileStore(directory: directory, vault: ForbiddenVault()),
                                  service: ForbiddenSubscriptionFetcher(), automaticRefresh: false)
        for name in ["Node A", "Node B"] {
            try library.saveNode(ProxyNode(name: name, server: "example.test", port: 443,
                                          cipher: "aes-256-gcm", password: "offline-fixture"))
        }
        try library.selectNode("Node A")
        try library.setAutoSelect(AutoSelectSettings(enabled: automatic))
        helper = RecordingHelper(); self.preferences = preferences; network = TestStartupNetwork()
        model = AppModel(library: library, client: helper, preferences: preferences, signed: signed, startupNetwork: network)
    }
    func markRunning() async {
        helper.current = ServiceStatus(phase: .active, tunEnabled: true, coreRunning: true, generation: 1)
        await model.refreshStatus()
    }
    func disk() throws -> LibrarySnapshot {
        try JSONDecoder().decode(LibrarySnapshot.self, from: Data(contentsOf: directory.appendingPathComponent("profile.json")))
    }
    func rejectWrites() throws {
        try FileManager.default.linkItem(at: directory.appendingPathComponent("profile.json"),
                                         to: directory.appendingPathComponent("write-failure-hardlink"))
    }
}

@MainActor func runAppModelTests() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("clairroute-model-tests-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }

    let startup = try ModelFixture(directory: directory.appendingPathComponent("startup"), automatic: true)
    // Historical auto-connect values do not opt into the new launch choice.
    try check(startup.model.launchConnection == .manual && startup.model.startLaunchConnection() == nil,
              "upgrading defaults to manual and does not create a startup task")
    startup.model.startObserving()
    defer { startup.model.stopObserving() }
    for _ in 0..<100 where startup.helper.statusReads == 0 { await Task.yield() }
    try check(startup.helper.statusReads > 0, "startup reads Helper status")
    try check(startup.preferences.values["ClairRoute.autoConnect"] as? Bool == false, "legacy auto-connect preference is retired")
    try check(startup.helper.applied.isEmpty && startup.helper.stops == 0 && startup.helper.heartbeats == 0,
              "startup with automatic node selection never connects or mutates the idle Helper")
    startup.model.stopObserving()
    await startup.model.chooseNode("Node B")
    await startup.model.setAutoSelect(AutoSelectSettings(enabled: true))
    await startup.model.changeMode(.global)
    await startup.model.applySavedConfiguration()
    await startup.model.refreshStatus()
    await startup.model.measureDelay("Node B")
    try check(startup.helper.applied.isEmpty && startup.helper.stops == 0 && startup.helper.inspections == 0,
              "editing, applying saved settings, checking status and delay attempts do not connect while stopped")
    await startup.model.setTUN(true)
    try check(startup.helper.applied.count == 1 && startup.helper.applied[0].tunEnabled
              && !startup.helper.applied[0].systemProxyEnabled && startup.model.status.coreRunning,
              "only an explicit TUN action starts the selected proxy mode")

    let choice = try ModelFixture(directory: directory.appendingPathComponent("launch-choice"))
    choice.model.setLaunchConnection(.automatic)
    try check(choice.model.startLaunchConnection() == nil && choice.helper.applied.isEmpty && choice.network.starts == 0,
              "selecting automatic saves next-launch behavior without connecting now")
    let relaunched = try ModelFixture(directory: directory.appendingPathComponent("launch-persisted"), preferences: choice.preferences)
    await relaunched.model.startLaunchConnection(timeout: .seconds(1), retryDelay: .milliseconds(1))?.value
    try check(relaunched.model.launchConnection == .automatic && relaunched.helper.applied.count == 1
              && relaunched.helper.applied[0].tunEnabled && !relaunched.helper.applied[0].systemProxyEnabled,
              "new process honors automatic preference and first use defaults to TUN only")
    _ = await relaunched.model.stopAndRestore()
    try check(relaunched.model.startLaunchConnection() == nil && relaunched.helper.applied.count == 1,
              "stopping and reopening a window never schedules a second automatic connection")

    for takeover in StartupTakeover.allCases {
        let preferences = TestPreferences()
        preferences.set(LaunchConnection.automatic.rawValue, forKey: LaunchConnection.preferenceKey)
        preferences.set(takeover.rawValue, forKey: StartupTakeover.preferenceKey)
        let fixture = try ModelFixture(directory: directory.appendingPathComponent("launch-\(takeover.rawValue)"), preferences: preferences)
        fixture.helper.failedStatusReads = 1
        await fixture.model.startLaunchConnection(timeout: .seconds(1), retryDelay: .milliseconds(1))?.value
        try check(fixture.helper.statusReads >= 2 && fixture.helper.applied.count == 1
                  && fixture.helper.applied[0].tunEnabled == takeover.tunEnabled
                  && fixture.helper.applied[0].systemProxyEnabled == takeover.systemProxyEnabled
                  && fixture.helper.applied[0].trialMode == false,
                  "automatic launch waits for Helper readiness then restores the saved normal mode")
        try check(fixture.network.starts == 1 && fixture.network.stops == 1,
                  "startup network monitoring stops after the single attempt")
    }

    func autoPreferences() -> TestPreferences {
        let result = TestPreferences()
        result.set(LaunchConnection.automatic.rawValue, forKey: LaunchConnection.preferenceKey)
        return result
    }
    let blockedStates: [ServiceStatus] = [
        ServiceStatus(phase: .needsAttention, recoveryPending: true),
        ServiceStatus(phase: .restoring),
        ServiceStatus(phase: .idle, tunEnabled: true),
        ServiceStatus(phase: .idle, systemProxyEnabled: true),
        ServiceStatus(phase: .active, tunEnabled: true, coreRunning: true),
    ]
    for (index, state) in blockedStates.enumerated() {
        let fixture = try ModelFixture(directory: directory.appendingPathComponent("launch-blocked-\(index)"), preferences: autoPreferences())
        fixture.helper.current = state
        await fixture.model.startLaunchConnection(timeout: .milliseconds(10), retryDelay: .milliseconds(1))?.value
        try check(fixture.helper.applied.isEmpty && fixture.helper.stops == 0,
                  "automatic launch never replaces an active session or bypasses network recovery")
    }
    let offline = try ModelFixture(directory: directory.appendingPathComponent("launch-offline"), preferences: autoPreferences())
    offline.network.isAvailable = false
    await offline.model.startLaunchConnection(timeout: .milliseconds(10), retryDelay: .milliseconds(1))?.value
    try check(offline.helper.applied.isEmpty && offline.model.error != nil && offline.network.stops == 1,
              "offline launch stops waiting at the deadline and reports that no connection started")
    let unsigned = try ModelFixture(directory: directory.appendingPathComponent("launch-unsigned"), preferences: autoPreferences(), signed: false)
    try check(unsigned.model.startLaunchConnection() == nil && unsigned.network.starts == 0,
              "unsigned builds never schedule automatic network activation")

    let rejected = try ModelFixture(directory: directory.appendingPathComponent("launch-rejected"), preferences: autoPreferences())
    rejected.helper.failApply = true
    await rejected.model.startLaunchConnection(timeout: .seconds(1), retryDelay: .milliseconds(1))?.value
    try check(rejected.helper.applied.count == 1 && rejected.model.error != nil && rejected.model.startLaunchConnection() == nil,
              "a failed startup Apply is shown and never retried automatically")

    let cancelled = try ModelFixture(directory: directory.appendingPathComponent("launch-cancelled"), preferences: autoPreferences())
    var reply: CheckedContinuation<Void, Never>?
    cancelled.helper.beforeStatus = { await withCheckedContinuation { reply = $0 } }
    let pending = cancelled.model.startLaunchConnection(timeout: .seconds(1), retryDelay: .milliseconds(1))
    for _ in 0..<100 where reply == nil { await Task.yield() }
    try check(reply != nil, "cancellation fixture reached the suspended Helper status reply")
    cancelled.model.setLaunchConnection(.manual)
    reply?.resume()
    await pending?.value
    try check(cancelled.helper.applied.isEmpty && !cancelled.model.busy,
              "switching to manual cancels a pending startup even when the Helper replies later")

    let lostNetwork = try ModelFixture(directory: directory.appendingPathComponent("launch-lost-network"), preferences: autoPreferences())
    lostNetwork.helper.beforeStatus = { lostNetwork.network.isAvailable = false }
    await lostNetwork.model.startLaunchConnection(timeout: .milliseconds(10), retryDelay: .milliseconds(1))?.value
    lostNetwork.helper.beforeStatus = nil
    try check(lostNetwork.helper.applied.isEmpty, "network readiness is rechecked after an asynchronous Helper reply")
    let lateReply = try ModelFixture(directory: directory.appendingPathComponent("launch-late-reply"), preferences: autoPreferences())
    lateReply.helper.beforeStatus = { try? await Task.sleep(for: .milliseconds(15)) }
    await lateReply.model.startLaunchConnection(timeout: .milliseconds(5), retryDelay: .milliseconds(1))?.value
    try check(lateReply.helper.applied.isEmpty && lateReply.model.error != nil,
              "a Helper reply arriving after the startup deadline cannot activate the proxy")

    let modes = try ModelFixture(directory: directory.appendingPathComponent("remember-modes"))
    await modes.model.setSystemProxy(true)
    _ = await modes.model.stopAndRestore()
    try check(modes.model.startupTakeover == .systemProxy, "ordinary success is remembered across Stop")
    await modes.model.startLimitedTrial()
    _ = await modes.model.stopAndRestore()
    modes.helper.failApply = true
    await modes.model.setTUN(true)
    try check(modes.model.startupTakeover == .systemProxy
              && modes.preferences.string(forKey: StartupTakeover.preferenceKey) == StartupTakeover.systemProxy.rawValue,
              "trial sessions and failed requests never overwrite the last successful ordinary mode")

    let selection = try ModelFixture(directory: directory.appendingPathComponent("selection"), automatic: true)
    await selection.markRunning()
    await selection.model.chooseNode("Node B")
    try check(selection.helper.applied.count == 1 && selection.helper.applied[0].profile.selectedNode == "Node B"
              && !selection.helper.applied[0].profile.autoSelect.enabled,
              "manual selection from automatic mode applies the complete updated profile")
    try check(try selection.disk().selectedNode == "Node B" && !selection.disk().autoSelect.enabled,
              "manual selection and automatic setting persist together")

    let delays = try ModelFixture(directory: directory.appendingPathComponent("queued-delays"))
    await delays.markRunning()
    async let first: Void = delays.model.measureDelay("Node A")
    async let second: Void = delays.model.measureDelay("Node B")
    _ = await (first, second)
    try check(delays.model.delays["Node A"] == "42 ms" && delays.model.delays["Node B"] == "42 ms"
              && delays.model.error == nil, "rapid delay clicks are queued instead of reported as unavailable")

    let measured = try ModelFixture(directory: directory.appendingPathComponent("core-delays"))
    await measured.markRunning()
    measured.helper.proxySnapshots = [
        ProxySnapshot(name: "PROXY", type: "Selector", selected: ConfigurationBuilder.autoPolicy, members: [], alive: true),
        ProxySnapshot(name: ConfigurationBuilder.autoPolicy, type: "URLTest", selected: "Node B", members: ["Node A", "Node B"], alive: true),
        ProxySnapshot(name: "Node A", type: "Selector", selected: nil, members: [], alive: false, delay: 0),
        ProxySnapshot(name: "Node B", type: "Selector", selected: nil, members: [], alive: true, delay: 87)]
    await measured.model.setAutoSelect(AutoSelectSettings(enabled: true, candidateCount: 2))
    try check(measured.model.autoSelectedNode == "Node B" && measured.model.delays["Node A"] == "不可用"
              && measured.model.delays["Node B"] == "87 ms", "the core's own candidate measurements appear in the node list")
    let nextProfile = try measured.library.runtimeProfile(mode: .rule)
    try check(measured.library.autoSelect.lastChoice == "Node B"
              && ConfigurationBuilder.autoSelectCandidates(nextProfile) == ["Node B", "Node A"],
              "the next session lists the core's last automatic choice first")

    let bar = try ModelFixture(directory: directory.appendingPathComponent("status-menu"))
    var windowsShown = 0
    let statusMenu = StatusMenu(model: bar.model) { windowsShown += 1 }
    func item(_ title: String, in menu: NSMenu? = nil) -> NSMenuItem? {
        statusMenu.rebuild()
        return (menu ?? statusMenu.menu).items.first { $0.title == title }
    }
    func choose(_ title: String) async {
        guard let found = item(title), found.isEnabled, let action = found.action else { return }
        _ = (found.target as? NSObject)?.perform(action)
        for _ in 0..<20 { await Task.yield() }
    }
    try check(StatusIcon(bar.model) == .off && item("开启代理")?.isEnabled == false,
              "before the Helper answers, the icon is off rather than a warning and proxying cannot start")
    await bar.model.refreshStatus()
    await choose("开启代理")
    try check(bar.helper.applied.count == 1 && bar.helper.applied[0].tunEnabled && !bar.helper.applied[0].systemProxyEnabled
              && StatusIcon(bar.model) == .on && item("关闭代理")?.subtitle == "已连接 · TUN", "the menu turns on the last successful takeover")
    await choose("全局")
    try check(bar.model.mode == .global && item("全局")?.state == .on && item("规则")?.state == .off, "the menu switches the outbound mode")
    statusMenu.rebuild()
    let nodeMenu = statusMenu.menu.items.first { $0.title == "节点" }?.submenu
    try check(nodeMenu?.items.first { $0.title == "Node A" }?.state == .on && nodeMenu?.items.first { $0.title == "Node B" }?.state == .off,
              "the node submenu marks the selected node")
    bar.helper.proxySnapshots = [
        ProxySnapshot(name: "PROXY", type: "Selector", selected: ConfigurationBuilder.autoPolicy, members: [], alive: true),
        ProxySnapshot(name: ConfigurationBuilder.autoPolicy, type: "URLTest", selected: "Node B", members: ["Node A", "Node B"], alive: true)]
    await bar.model.setAutoSelect(AutoSelectSettings(enabled: true, candidateCount: 2))
    statusMenu.rebuild()
    let autoMenu = statusMenu.menu.items.first { $0.title == "节点" }?.submenu
    try check(autoMenu?.items.first?.state == .on && autoMenu?.items.first?.subtitle == "Node B"
              && autoMenu?.items.dropFirst().allSatisfy { $0.state == .off } == true,
              "automatic selection names its current node and leaves the node list unmarked")
    await bar.model.setAutoSelect(AutoSelectSettings(enabled: false))
    await choose("打开 ClairRoute")
    try check(windowsShown == 1, "the menu opens the main window")
    await choose("关闭代理")
    try check(bar.helper.stops == 1 && StatusIcon(bar.model) == .off && item("开启代理")?.subtitle == "未连接", "the menu turns the proxy off")
    try check(statusMenu.menu.items.last?.keyEquivalent == "q" && Set(StatusIcon.allCases.map { $0.image.tiffRepresentation }).count == 4,
              "the menu ends with Quit and every state has its own template icon")

    let direct = try ModelFixture(directory: directory.appendingPathComponent("direct-selection"))
    await direct.markRunning()
    await direct.model.chooseNode("Node B")
    try check(direct.helper.selections == ["Node B"] && direct.helper.applied.isEmpty
              && (try direct.disk().selectedNode) == "Node B" && direct.model.error == nil,
              "a manual switch within the same source selects PROXY directly without reloading")
    let fallback = try ModelFixture(directory: directory.appendingPathComponent("direct-fallback"))
    await fallback.markRunning(); fallback.helper.failSelect = true
    await fallback.model.chooseNode("Node B")
    try check(fallback.helper.applied.count == 1 && fallback.helper.applied[0].profile.selectedNode == "Node B"
              && fallback.model.error == nil, "a failed direct switch falls back to a full apply")

    let saveFailure = try ModelFixture(directory: directory.appendingPathComponent("save-failure"), automatic: true)
    await saveFailure.markRunning()
    try saveFailure.rejectWrites()
    await saveFailure.model.chooseNode("Node B")
    try check(saveFailure.helper.applied.isEmpty && saveFailure.helper.stops == 0
              && saveFailure.library.selectedNode == "Node A" && saveFailure.library.autoSelect.enabled
              && saveFailure.model.error != nil, "failed persistence never changes the live automatic session")

    let applyFailure = try ModelFixture(directory: directory.appendingPathComponent("apply-failure"), automatic: true)
    await applyFailure.markRunning(); applyFailure.helper.failApply = true
    await applyFailure.model.chooseNode("Node B")
    try check(try applyFailure.disk().selectedNode == "Node A" && applyFailure.disk().autoSelect.enabled
              && applyFailure.library.selectedNode == "Node A" && applyFailure.library.autoSelect.enabled,
              "rejected node change restores selection and automatic mode in memory and on disk")
    try check(applyFailure.model.error != nil && applyFailure.model.status.coreRunning && !applyFailure.model.busy,
              "rejected apply retains the previous session and exposes the failure")

    let autoFailure = try ModelFixture(directory: directory.appendingPathComponent("automatic-failure"))
    await autoFailure.markRunning(); autoFailure.helper.failApply = true
    await autoFailure.model.setAutoSelect(AutoSelectSettings(enabled: true))
    try check(try !autoFailure.disk().autoSelect.enabled && !autoFailure.library.autoSelect.enabled
              && autoFailure.helper.stops == 0 && autoFailure.model.error != nil,
              "rejected automatic-mode apply rolls back its durable preference")

    // Make the second disk write fail, after saving the new setting but before the rejected apply returns.
    for stopFails in [false, true] {
        let failure = try ModelFixture(directory: directory.appendingPathComponent("rollback-failure-\(stopFails)"))
        await failure.markRunning(); failure.helper.failApply = true; failure.helper.failStop = stopFails
        failure.helper.beforeApply = { try failure.rejectWrites() }
        await failure.model.setAutoSelect(AutoSelectSettings(enabled: true))
        failure.helper.beforeApply = nil
        try check(failure.helper.stops == 1 && !failure.model.busy, "failed durable rollback explicitly requests network restoration")
        try check(stopFails ? failure.model.needsAttention : !failure.model.status.coreRunning,
                  "rollback failure reports unconfirmed recovery or confirms the stopped session")
        try check(failure.model.error?.contains(stopFails ? "未确认" : "代理已关闭") == true,
                  "rollback failure is never silently discarded")
    }
    let rotating = RotatingSubscription()
    let rotatingLibrary = AppLibraryModel(store: ProfileStore(directory: directory.appendingPathComponent("rotating"),
                                                              vault: ForbiddenVault()),
                                          service: rotating, automaticRefresh: false)
    try rotatingLibrary.addSubscription(name: "Rotating", url: "https://example.test/rotating", interval: 86_400)
    let rotatingID = rotatingLibrary.subscriptions[0].id
    try await rotatingLibrary.refreshSubscription(id: rotatingID)
    try rotatingLibrary.setAutoSelect(AutoSelectSettings(enabled: true, candidateCount: 2))
    let rotatingHelper = RecordingHelper()
    let rotatingModel = AppModel(library: rotatingLibrary, client: rotatingHelper, preferences: TestPreferences(), signed: true)
    rotatingHelper.current = ServiceStatus(phase: .active, tunEnabled: true, coreRunning: true, generation: 1)
    await rotatingModel.refreshStatus()
    func settle() async { for _ in 0..<20 { await Task.yield() } }
    try await rotatingLibrary.refreshSubscription(id: rotatingID); await settle()
    try check(rotatingHelper.applied.isEmpty, "a refresh with unchanged addresses does not reload the running core")
    await rotating.rotate(to: "198.51.100.2")
    try await rotatingLibrary.refreshSubscription(id: rotatingID); await settle()
    try check(rotatingHelper.applied.count == 1
              && rotatingHelper.applied[0].profile.nodes.allSatisfy { $0.server == "198.51.100.2" },
              "rotated subscription addresses are applied to the running session once")
    // Every candidate failed its last automatic check: refresh once, not again within 10 minutes.
    rotatingHelper.proxySnapshots = [
        ProxySnapshot(name: "PROXY", type: "Selector", selected: ConfigurationBuilder.autoPolicy, members: [], alive: true),
        ProxySnapshot(name: "First", type: "Selector", selected: nil, members: [], alive: false, delay: 0),
        ProxySnapshot(name: "Second", type: "Selector", selected: nil, members: [], alive: false, delay: 0)]
    await rotating.rotate(to: "198.51.100.3")
    let before = await rotating.calls
    await rotatingModel.setAutoSelect(AutoSelectSettings(enabled: true, candidateCount: 3)); await settle()
    let afterFirst = await rotating.calls
    await rotatingModel.setAutoSelect(AutoSelectSettings(enabled: true, candidateCount: 2)); await settle()
    let afterSecond = await rotating.calls
    try check(afterFirst == before + 1 && afterSecond == afterFirst
              && rotatingHelper.applied.last?.profile.nodes.allSatisfy({ $0.server == "198.51.100.3" }) == true,
              "all candidates failing refreshes the subscription once and applies the new addresses")

    let refreshed = AppLibraryModel(store: ProfileStore(directory: directory.appendingPathComponent("refresh-messages"),
                                                        vault: ForbiddenVault()),
                                    service: RefreshResults(), automaticRefresh: false)
    try refreshed.addSubscription(name: "Example source", url: "https://example.test/sub", interval: 300)
    let helper = RecordingHelper()
    let refreshModel = AppModel(library: refreshed, client: helper, preferences: TestPreferences(), signed: true)
    let subscriptionID = refreshed.subscriptions[0].id
    await refreshModel.refreshSubscription(subscriptionID)
    try check(refreshed.error?.contains("503") == true && refreshModel.error == nil,
              "failed refresh has one actionable library error, not a stale duplicate")
    // An automatic retry calls the library directly, without the manual button clearing AppModel.
    try await refreshed.refreshSubscription(id: subscriptionID)
    try check(refreshed.error == nil && refreshModel.error == nil && !refreshModel.notice.isEmpty,
              "a successful background retry removes the previous refresh error")
    try check(refreshModel.pendingWarnings.isEmpty, "routine template normalization never shows as a persistent warning")
    await refreshModel.refreshSubscription(subscriptionID)
    try check(refreshModel.pendingWarnings.count == 1 && refreshModel.pendingWarnings[0].contains("不支持的规则"),
              "partially skipped rules still create a visible warning")
    await refreshModel.refreshSubscription(subscriptionID)
    refreshModel.expireNotice(id: refreshModel.noticeID)
    try check(refreshModel.notice.isEmpty && refreshModel.pendingWarnings.count == 1,
              "success and its expiry do not silently dismiss partial-import warnings")
    refreshModel.dismissWarnings()
    try check(refreshModel.pendingWarnings.isEmpty && helper.applied.isEmpty,
              "warnings can be dismissed manually and all refresh scenarios leave proxying stopped")
    print("App lifecycle: manual-default/opt-in automatic launch, cancellation, readiness, remembered modes and failure recovery passed with a mock Helper")
    print("Refresh messages: failure, automatic recovery, routine template notes and persistent partial-import warnings passed")
}
