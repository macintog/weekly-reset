import AppKit
import Combine
import Foundation
import os

@MainActor
final class LimitMonitor: ObservableObject {
  @Published private(set) var state: MonitorState = .idle
  @Published private(set) var sourceEntries: [QuotaSourceEntry] = []
  @Published private(set) var isRefreshing = false
  @Published private(set) var notificationState: NotificationPermissionState = .notDetermined
  @Published private(set) var sourcePath = "Resolving"
  @Published private(set) var lastError: String?
  @Published private(set) var codexDetected = false
  @Published private(set) var antigravityDetected = false
  @Published var preferences: Preferences {
    didSet {
      preferences.save(to: defaults)
      if oldValue.sourceOrder != preferences.sourceOrder
        || oldValue.codexEnabled != preferences.codexEnabled
        || oldValue.antigravityEnabled != preferences.antigravityEnabled {
        syncPublishedState()
      }
    }
  }

  private let defaults: UserDefaults?
  var isFixture: Bool {
    configuration.fixturePath != nil
      || configuration.antigravityFixturePath != nil
      || configuration.notificationOverride != nil
  }

  var lastSuccess: Date? {
    let dates = activeOrderedSources.compactMap { lastSuccessBySource[$0] }
    return dates.max()
  }

  var activeOrderedSources: [QuotaSourceID] {
    preferences.orderedEnabledSources
  }

  var shouldShowAntigravityPrompt: Bool {
    preferences.codexEnabled
      && !preferences.antigravityEnabled
      && !preferences.dismissedAntigravityPrompt
      && antigravityDetected
      && !isFixture
  }

  let buildIdentity: BuildIdentity

  private let configuration: AppConfiguration
  private let resolver: CodexExecutableResolver
  private let antigravityResolver: AntigravityExecutableResolver
  private let antigravityCommandRunner: AntigravityUsageClient.CommandRunner
  private let notifier: UserNotificationManaging
  private let appServerRequestTimeout: TimeInterval
  private let antigravityRequestTimeout: TimeInterval
  private let startupRetryDelayNanoseconds: UInt64
  private let nowProvider: () -> Date
  private let logger = Logger(subsystem: "com.macintog.codexweeklyreset", category: "LimitMonitor")

  private var client: CodexAppServerClient?
  private var clientPath: String?
  private var antigravityClient: AntigravityUsageClient?
  private var antigravityClientPath: String?
  private var cachedAntigravityExecutable: AntigravityExecutable?

  private var statesBySource: [QuotaSourceID: QuotaSourceState] = [:]
  private var sourcePathsBySource: [QuotaSourceID: String] = [:]
  private var lastSuccessBySource: [QuotaSourceID: Date] = [:]
  private var previousSnapshotsBySource: [QuotaSourceID: RateLimitSnapshot] = [:]
  private var generationBySource: [QuotaSourceID: UInt64] = [.codex: 0, .antigravity: 0]
  private var handledResetExpiryAlerts: Set<ResetCreditExpiryAlert> = []

  private var codexRefreshing = false
  private var antigravityRefreshing = false
  private var codexPendingRefresh = false
  private var antigravityPendingRefresh = false
  private var antigravityConsecutiveFailures = 0
  private var antigravityNextRetryAt: Date?
  private var screenAsleep = false
  private var screenLocked = false
  private let hadPriorCodexInstallation: Bool

  private var codexPollTask: Task<Void, Never>?
  private var antigravityPollTask: Task<Void, Never>?
  private var notificationAuthorizationTask: Task<Void, Never>?
  private var hasStarted = false
  private var needsUpdateRefresh = false
  private var isUpdateFollowup = false
  private var wakePending = false

  private var antigravityPollingPaused: Bool {
    screenAsleep || screenLocked
  }

  init(
    configuration: AppConfiguration,
    resolver: CodexExecutableResolver,
    antigravityResolver: AntigravityExecutableResolver = AntigravityExecutableResolver(includeFallbacks: false),
    antigravityCommandRunner: @escaping AntigravityUsageClient.CommandRunner = { await AntigravityUsageClient.runCommand(executableURL: $0, arguments: $1, timeout: $2) },
    notifier: UserNotificationManaging,
    defaults: UserDefaults? = nil,
    buildIdentity: BuildIdentity = .current,
    appServerRequestTimeout: TimeInterval = 8,
    antigravityRequestTimeout: TimeInterval = 15,
    startupRetryDelayNanoseconds: UInt64 = 250_000_000,
    nowProvider: @escaping () -> Date = Date.init
  ) {
    self.configuration = configuration
    self.resolver = resolver
    self.antigravityResolver = antigravityResolver
    self.antigravityCommandRunner = antigravityCommandRunner
    self.notifier = notifier
    self.defaults = defaults
    self.buildIdentity = buildIdentity
    self.appServerRequestTimeout = appServerRequestTimeout
    self.antigravityRequestTimeout = antigravityRequestTimeout
    self.startupRetryDelayNanoseconds = startupRetryDelayNanoseconds
    self.nowProvider = nowProvider
    self.hadPriorCodexInstallation = defaults.map(Self.hasPriorCodexInstallation(in:)) ?? false

    var loaded = Preferences.load(from: defaults)
    if let forced = configuration.forcedSources {
      loaded.codexEnabled = forced.contains(.codex)
      loaded.antigravityEnabled = forced.contains(.antigravity)
      loaded.hasExplicitSourceSelection = true
    } else if configuration.antigravityFixturePath != nil && configuration.fixturePath == nil {
      loaded.codexEnabled = false
      loaded.antigravityEnabled = true
      loaded.hasExplicitSourceSelection = true
    } else if configuration.fixturePath != nil && configuration.antigravityFixturePath != nil {
      loaded.codexEnabled = true
      loaded.antigravityEnabled = true
      loaded.hasExplicitSourceSelection = true
    } else if configuration.fixturePath != nil {
      loaded.codexEnabled = true
      loaded.antigravityEnabled = false
      loaded.hasExplicitSourceSelection = true
    }

    self.preferences = loaded
    syncPublishedState()
  }

  private static func hasPriorCodexInstallation(in defaults: UserDefaults) -> Bool {
    defaults.data(forKey: Preferences.key) != nil
      || defaults.object(forKey: "SUHasLaunchedBefore") != nil
      || defaults.object(forKey: "SULastCheckTime") != nil
  }

  static func live(configuration: AppConfiguration = .live()) -> LimitMonitor {
    let notifier: UserNotificationManaging
    if let override = configuration.notificationOverride {
      notifier = FixedNotificationService(state: override)
    } else {
      notifier = SystemNotificationService()
    }

    let isFixture = configuration.fixturePath != nil
      || configuration.antigravityFixturePath != nil
      || configuration.notificationOverride != nil

    return LimitMonitor(
      configuration: configuration,
      resolver: CodexExecutableResolver(
        configuredPath: configuration.configuredCodexPath,
        includeFallbacks: !configuration.disableCodexFallbacks
      ),
      antigravityResolver: AntigravityExecutableResolver(
        configuredPath: configuration.configuredAntigravityPath,
        includeFallbacks: !configuration.disableAntigravityFallbacks
      ),
      notifier: notifier,
      defaults: isFixture ? nil : .standard
    )
  }

  func start() {
    guard !hasStarted else {
      return
    }
    hasStarted = true

    notificationAuthorizationTask = Task { [weak self] in
      await self?.updateNotificationAuthorization()
    }
    Task { [weak self] in
      guard let self else { return }
      if defaults != nil && !preferences.hasExplicitSourceSelection && !isFixture && configuration.forcedSources == nil {
        await detectInstalledSources()
        await refreshAll(trigger: .startup)
      } else {
        // Don't delay Codex startup waiting on passive agy binary discovery.
        if !isFixture && configuration.forcedSources == nil {
          Task { [weak self] in
            await self?.detectAntigravityPassively()
          }
        }
        await refreshAll(trigger: .startup)
      }
      startPolling()
    }
  }

  func refreshNow() {
    Task {
      antigravityNextRetryAt = nil
      antigravityConsecutiveFailures = 0
      await refreshAll(trigger: .manual)
    }
  }

  func retrySource(_ source: QuotaSourceID) {
    Task {
      switch source {
      case .codex:
        await refreshCodex(trigger: .manual)
      case .antigravity:
        antigravityNextRetryAt = nil
        antigravityConsecutiveFailures = 0
        await refreshAntigravity(trigger: .manual)
      }
    }
  }

  func refreshIfStaleOnPopoverOpen() {
    guard preferences.antigravityEnabled else { return }
    if case .signedOut = statesBySource[.antigravity] {
      return
    }
    let now = nowProvider()
    if let nextRetry = antigravityNextRetryAt, now < nextRetry {
      return
    }
    if let last = lastSuccessBySource[.antigravity], now.timeIntervalSince(last) <= 60 {
      return
    }
    Task { [weak self] in
      await self?.refreshAntigravity(trigger: .popoverOpen)
    }
  }

  func setScreenAsleep(_ asleep: Bool) {
    let wasPaused = antigravityPollingPaused
    screenAsleep = asleep
    if wasPaused && !antigravityPollingPaused {
      refreshAntigravityIfStaleAfterResume()
    }
  }

  func setScreenLocked(_ locked: Bool) {
    let wasPaused = antigravityPollingPaused
    screenLocked = locked
    if wasPaused && !antigravityPollingPaused {
      refreshAntigravityIfStaleAfterResume()
    }
  }

  private func refreshAntigravityIfStaleAfterResume() {
    guard preferences.antigravityEnabled else { return }
    if case .signedOut = statesBySource[.antigravity] {
      return
    }
    let now = nowProvider()
    if let nextRetry = antigravityNextRetryAt, now < nextRetry {
      return
    }
    if let last = lastSuccessBySource[.antigravity], now.timeIntervalSince(last) < configuration.pollInterval {
      return
    }
    Task { [weak self] in
      await self?.refreshAntigravity(trigger: .scheduled)
    }
  }

  func enableAntigravityFromPrompt() {
    setSourceEnabled(.antigravity, enabled: true)
  }

  func dismissAntigravityPrompt() {
    preferences.dismissedAntigravityPrompt = true
  }

  func setSourceEnabled(_ source: QuotaSourceID, enabled: Bool) {
    switch source {
    case .codex:
      if !enabled && !preferences.antigravityEnabled { return }
      guard preferences.codexEnabled != enabled || !preferences.hasExplicitSourceSelection else { return }
      generationBySource[.codex, default: 0] &+= 1
      var updated = preferences
      updated.codexEnabled = enabled
      updated.hasExplicitSourceSelection = true
      preferences = updated
      if !enabled {
        codexPendingRefresh = false
        codexPollTask?.cancel()
        codexPollTask = nil
        statesBySource[.codex] = nil
        lastSuccessBySource[.codex] = nil
        previousSnapshotsBySource[.codex] = nil
        sourcePathsBySource[.codex] = nil
        let existingClient = client
        client = nil
        clientPath = nil
        Task { await existingClient?.stop() }
      } else if hasStarted {
        statesBySource[.codex] = .loading(lastKnown: nil)
        startCodexPolling()
        Task { [weak self] in await self?.refreshCodex(trigger: .manual) }
      }

    case .antigravity:
      if !enabled && !preferences.codexEnabled { return }
      guard preferences.antigravityEnabled != enabled || !preferences.hasExplicitSourceSelection else { return }
      generationBySource[.antigravity, default: 0] &+= 1
      var updated = preferences
      updated.antigravityEnabled = enabled
      updated.hasExplicitSourceSelection = true
      if !enabled {
        updated.dismissedAntigravityPrompt = true
      }
      preferences = updated
      if !enabled {
        antigravityPendingRefresh = false
        antigravityPollTask?.cancel()
        antigravityPollTask = nil
        antigravityNextRetryAt = nil
        antigravityConsecutiveFailures = 0
        statesBySource[.antigravity] = nil
        lastSuccessBySource[.antigravity] = nil
        previousSnapshotsBySource[.antigravity] = nil
        sourcePathsBySource[.antigravity] = nil
      } else if hasStarted {
        antigravityNextRetryAt = nil
        antigravityConsecutiveFailures = 0
        statesBySource[.antigravity] = .loading(lastKnown: nil)
        startAntigravityPolling()
        Task { [weak self] in await self?.refreshAntigravity(trigger: .manual) }
      }
    }
    syncPublishedState()
  }

  func didWake() async {
    screenAsleep = false
    let agySignedOut: Bool = {
      if case .signedOut = statesBySource[.antigravity] { return true }
      return false
    }()

    if preferences.codexEnabled {
      statesBySource[.codex] = .loading(lastKnown: nil)
      if lastError != nil { lastError = nil }
    }
    if preferences.antigravityEnabled && !agySignedOut && !screenLocked {
      antigravityNextRetryAt = nil
      let preserved = statesBySource[.antigravity]?.displaySnapshot
      statesBySource[.antigravity] = .loading(lastKnown: preserved)
    }
    syncPublishedState()

    if codexRefreshing {
      wakePending = true
      if preferences.antigravityEnabled && !agySignedOut && !screenLocked {
        await refreshAntigravity(trigger: .wake)
      }
      return
    }

    let runCodex = preferences.codexEnabled
    let runAgy = preferences.antigravityEnabled && !agySignedOut && !screenLocked
    if runCodex && runAgy {
      async let c: Void = refreshCodex(trigger: .wake)
      async let a: Void = refreshAntigravity(trigger: .wake)
      _ = await (c, a)
    } else if runCodex {
      await refreshCodex(trigger: .wake)
    } else if runAgy {
      await refreshAntigravity(trigger: .wake)
    }
  }

  func checkPermissions() async {
    await notificationAuthorizationTask?.value
    let status = await notifier.authorizationStatus()
    if status != notificationState { notificationState = status }
  }

  func sendTest() async throws {
    try await notifier.sendTest()
  }

  func quit() {
    Task {
      await client?.stop()
      NSApplication.shared.terminate(nil)
    }
  }

  deinit {
    codexPollTask?.cancel()
    antigravityPollTask?.cancel()
  }

  private func detectInstalledSources() async {
    async let codexResult = resolver.resolveDetailed()
    async let agyResult = antigravityResolver.resolveDetailed()
    let (codexDetail, agyDetail) = await (codexResult, agyResult)
    let hasCodex = codexDetail.executable != nil
    let agy = agyDetail.executable
    let hasAgy = agy != nil
    cachedAntigravityExecutable = agy
    codexDetected = hasCodex
    antigravityDetected = hasAgy

    guard !preferences.hasExplicitSourceSelection else { return }

    let codexInconclusive = !hasCodex && (codexDetail.inconclusive || hadPriorCodexInstallation)
    let agyInconclusive = !hasAgy && agyDetail.inconclusive

    var updated = preferences
    if hasAgy && !hasCodex && !codexInconclusive {
      updated.codexEnabled = false
      updated.antigravityEnabled = true
    } else if hasAgy && (hasCodex || codexInconclusive) {
      updated.codexEnabled = true
      updated.antigravityEnabled = true
    } else {
      updated.codexEnabled = true
      updated.antigravityEnabled = false
    }
    updated.hasExplicitSourceSelection = !(codexInconclusive || agyInconclusive)
    preferences = updated
    syncPublishedState()
  }

  private func detectAntigravityPassively() async {
    let agy = await antigravityResolver.resolve()
    cachedAntigravityExecutable = agy
    let detected = agy != nil
    if antigravityDetected != detected {
      antigravityDetected = detected
    }
  }

  private func startPolling() {
    if preferences.codexEnabled {
      startCodexPolling()
    }
    if preferences.antigravityEnabled {
      startAntigravityPolling()
    }
  }

  private func startCodexPolling() {
    codexPollTask?.cancel()
    let delay = UInt64(configuration.pollInterval * 1_000_000_000)
    codexPollTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: delay)
        } catch {
          return
        }
        guard let self, self.preferences.codexEnabled else { return }
        await self.refreshCodex(trigger: .scheduled)
      }
    }
  }

  private func startAntigravityPolling() {
    antigravityPollTask?.cancel()
    let delay = UInt64(configuration.pollInterval * 1_000_000_000)
    antigravityPollTask = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await Task.sleep(nanoseconds: delay)
        } catch {
          return
        }
        guard let self, self.preferences.antigravityEnabled else { return }
        guard !self.antigravityPollingPaused else { continue }
        if case .signedOut = self.statesBySource[.antigravity] {
          continue
        }
        if let nextRetry = self.antigravityNextRetryAt, self.nowProvider() < nextRetry {
          continue
        }
        await self.refreshAntigravity(trigger: .scheduled)
      }
    }
  }

  private func refreshAll(trigger: RefreshTrigger) async {
    let runCodex = preferences.codexEnabled
    let runAntigravity = preferences.antigravityEnabled

    if runCodex && runAntigravity {
      async let c: Void = refreshCodex(trigger: trigger)
      async let a: Void = refreshAntigravity(trigger: trigger)
      _ = await (c, a)
    } else if runCodex {
      await refreshCodex(trigger: trigger)
    } else if runAntigravity {
      await refreshAntigravity(trigger: trigger)
    }
  }

  private func updateNotificationAuthorization() async {
    notificationState = await notifier.authorizationStatus()
    logger.info("Notification authorization status \(self.notificationState.rawValue, privacy: .public)")
    if notificationState == .notDetermined {
      let previousActivationPolicy = NSApp.activationPolicy()
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)

      notificationState = await notifier.requestAuthorization()

      if previousActivationPolicy != .regular {
        NSApp.setActivationPolicy(previousActivationPolicy)
      }

      logger.info("Notification authorization request completed with \(self.notificationState.rawValue, privacy: .public)")
    }
  }

  private func isCurrentGeneration(_ generation: UInt64, for source: QuotaSourceID) -> Bool {
    let enabled = source == .codex ? preferences.codexEnabled : preferences.antigravityEnabled
    return enabled && generationBySource[source] == generation
  }

  private func refreshCodex(trigger: RefreshTrigger) async {
    guard preferences.codexEnabled else { return }
    if codexRefreshing {
      codexPendingRefresh = true
      return
    }
    codexPendingRefresh = false
    let generation = generationBySource[.codex, default: 0]

    codexRefreshing = true
    updateRefreshingFlag()
    if statesBySource[.codex] == nil || statesBySource[.codex] == .idle {
      statesBySource[.codex] = .loading(lastKnown: nil)
      syncPublishedState()
    }

    defer {
      codexRefreshing = false
      isUpdateFollowup = false
      needsUpdateRefresh = false
      updateRefreshingFlag()
      if wakePending {
        wakePending = false
        codexPendingRefresh = false
        Task { await didWake() }
      } else if codexPendingRefresh, preferences.codexEnabled {
        codexPendingRefresh = false
        Task { [weak self] in await self?.refreshCodex(trigger: .manual) }
      }
    }

    for pass in 0..<2 {
      guard isCurrentGeneration(generation, for: .codex) else { return }
      isUpdateFollowup = pass == 1
      needsUpdateRefresh = false
      do {
        let effectiveTrigger: RefreshTrigger = pass == 0 ? trigger : .update
        let snapshot = try await readCodexSnapshotWithRecovery(trigger: effectiveTrigger, generation: generation)
        if wakePending || !isCurrentGeneration(generation, for: .codex) { return }
        apply(snapshot, for: .codex)
        logger.info("Updated Codex weekly remaining \(snapshot.remainingPercent, privacy: .public)")
      } catch {
        if wakePending || !isCurrentGeneration(generation, for: .codex) { return }
        let message = error.localizedDescription
        logger.error("Codex refresh failed: \(message, privacy: .public)")
        let lastKnown = previousSnapshotsBySource[.codex]
        statesBySource[.codex] = .failed(message: message, lastKnown: lastKnown)
        syncPublishedState()
      }
      if !needsUpdateRefresh { break }
    }
  }

  private func refreshAntigravity(trigger: RefreshTrigger) async {
    guard preferences.antigravityEnabled else { return }
    if antigravityRefreshing {
      antigravityPendingRefresh = true
      return
    }
    antigravityPendingRefresh = false
    let generation = generationBySource[.antigravity, default: 0]

    antigravityRefreshing = true
    updateRefreshingFlag()
    if statesBySource[.antigravity] == nil || statesBySource[.antigravity] == .idle {
      statesBySource[.antigravity] = .loading(lastKnown: previousSnapshotsBySource[.antigravity])
      syncPublishedState()
    }

    defer {
      antigravityRefreshing = false
      updateRefreshingFlag()
      if antigravityPendingRefresh, preferences.antigravityEnabled {
        antigravityPendingRefresh = false
        Task { [weak self] in await self?.refreshAntigravity(trigger: .manual) }
      }
    }

    do {
      let refreshIdentity = trigger == .startup || trigger == .wake || trigger == .manual
      let snapshot = try await readAntigravitySnapshot(refreshIdentity: refreshIdentity, generation: generation)
      guard isCurrentGeneration(generation, for: .antigravity) else { return }
      antigravityConsecutiveFailures = 0
      antigravityNextRetryAt = nil
      apply(snapshot, for: .antigravity)
      logger.info("Updated Antigravity weekly remaining \(snapshot.remainingPercent, privacy: .public)")
    } catch let error as AntigravityUsageError where error.isSignedOut {
      guard isCurrentGeneration(generation, for: .antigravity) else { return }
      let message = error.localizedDescription
      logger.warning("Antigravity signed out: \(message, privacy: .public)")
      antigravityConsecutiveFailures = 0
      antigravityNextRetryAt = nil
      let lastKnown = previousSnapshotsBySource[.antigravity]
      statesBySource[.antigravity] = .signedOut(message: message, lastKnown: lastKnown)
      syncPublishedState()
    } catch {
      guard isCurrentGeneration(generation, for: .antigravity) else { return }
      let message = error.localizedDescription
      logger.error("Antigravity refresh failed: \(message, privacy: .public)")
      antigravityConsecutiveFailures += 1
      let backoff = min(1_800, configuration.pollInterval * pow(2, Double(min(antigravityConsecutiveFailures - 1, 3))))
      antigravityNextRetryAt = nowProvider().addingTimeInterval(backoff)
      let lastKnown = previousSnapshotsBySource[.antigravity]
      statesBySource[.antigravity] = .failed(message: message, lastKnown: lastKnown)
      syncPublishedState()
    }
  }

  private func readCodexSnapshotWithRecovery(trigger: RefreshTrigger, generation: UInt64) async throws -> RateLimitSnapshot {
    do {
      return try await readCodexSnapshot(generation: generation)
    } catch let error as MonitorError {
      guard trigger == .startup || trigger == .wake,
            case .appServerReadFailed = error,
            !wakePending,
            isCurrentGeneration(generation, for: .codex) else {
        throw error
      }

      logger.info("Retrying a transient app-server failure")
      try await Task.sleep(nanoseconds: trigger == .wake ? 2_000_000_000 : startupRetryDelayNanoseconds)
      guard !wakePending, isCurrentGeneration(generation, for: .codex) else { throw error }
      return try await readCodexSnapshot(generation: generation)
    }
  }

  private func readCodexSnapshot(generation: UInt64) async throws -> RateLimitSnapshot {
    if let fixturePath = configuration.fixturePath {
      updateSourcePath("Fixture", for: .codex)
      return try FixtureRateLimitSource.snapshot(from: fixturePath, checkedAt: nowProvider())
    }

    guard let executable = await resolver.resolve() else {
      updateSourcePath("Not found", for: .codex)
      throw MonitorError.codexNotFound
    }
    guard isCurrentGeneration(generation, for: .codex) else {
      throw CancellationError()
    }

    if !codexDetected { codexDetected = true }
    updateSourcePath(executable.path, for: .codex)

    if client == nil || clientPath != executable.path {
      await client?.stop()
      guard isCurrentGeneration(generation, for: .codex) else {
        throw CancellationError()
      }

      let newClient = CodexAppServerClient(
        executablePath: executable.path,
        requestTimeout: appServerRequestTimeout
      )
      await newClient.setRateLimitUpdateHandler { [weak self] update in
        Task { @MainActor in
          await self?.handleRateLimitUpdate(update)
        }
      }
      client = newClient
      clientPath = executable.path
    }

    guard let activeClient = client else {
      throw MonitorError.clientUnavailable
    }

    do {
      let envelope = try await activeClient.readRateLimits()
      if !isCurrentGeneration(generation, for: .codex) {
        await activeClient.stop()
        if client === activeClient {
          client = nil
          clientPath = nil
        }
        throw CancellationError()
      }
      return try RateLimitSnapshot.mainCodexWeekly(
        from: envelope,
        checkedAt: nowProvider(),
        sourcePath: executable.path
      )
    } catch {
      logger.warning("Codex app-server read failed: \(error.localizedDescription, privacy: .public)")
      await activeClient.stop()
      if client === activeClient {
        client = nil
        clientPath = nil
      }
      throw MonitorError.appServerReadFailed(error.localizedDescription)
    }
  }

  private func resolveAntigravityExecutableCached() async -> AntigravityExecutable? {
    if let cached = cachedAntigravityExecutable,
       antigravityResolver.fileIsExecutable(cached.path) {
      return cached
    }
    let resolved = await antigravityResolver.resolve()
    cachedAntigravityExecutable = resolved
    return resolved
  }

  private func readAntigravitySnapshot(refreshIdentity: Bool, generation: UInt64) async throws -> RateLimitSnapshot {
    if let fixturePath = configuration.antigravityFixturePath {
      updateSourcePath("Fixture", for: .antigravity)
      return try FixtureRateLimitSource.antigravitySnapshot(from: fixturePath, checkedAt: nowProvider())
    }

    guard let executable = await resolveAntigravityExecutableCached() else {
      updateSourcePath("Not found", for: .antigravity)
      throw AntigravityUsageError.executableNotFound
    }
    guard isCurrentGeneration(generation, for: .antigravity) else {
      throw CancellationError()
    }

    if !antigravityDetected { antigravityDetected = true }
    updateSourcePath(executable.path, for: .antigravity)

    if antigravityClient == nil || antigravityClientPath != executable.path {
      antigravityClient = AntigravityUsageClient(
        executablePath: executable.path,
        requestTimeout: antigravityRequestTimeout,
        runner: antigravityCommandRunner
      )
      antigravityClientPath = executable.path
    }

    guard let antigravityClient else {
      throw AntigravityUsageError.executableNotFound
    }

    return try await antigravityClient.readUsage(
      checkedAt: nowProvider(),
      refreshIdentity: refreshIdentity
    )
  }

  func handleRateLimitUpdate(_ update: RateLimitUpdate) async {
    guard preferences.codexEnabled else { return }
    guard update.limitId == nil || update.limitId == "codex" else { return }
    if codexRefreshing {
      if !isUpdateFollowup { needsUpdateRefresh = true }
      return
    }
    await refreshCodex(trigger: .update)
  }

  private func apply(_ snapshot: RateLimitSnapshot, for source: QuotaSourceID) {
    let rawPrevious = previousSnapshotsBySource[source]
    let accountSwitched: Bool = {
      guard let prevId = rawPrevious?.accountIdentity,
            let currId = snapshot.accountIdentity else {
        return false
      }
      return prevId != currId
    }()
    let previous = accountSwitched ? nil : rawPrevious

    if let previous, let event = LimitNotificationPolicy.event(
      previous: previous, current: snapshot, preferences: preferences
    ) {
      Task {
        await notificationAuthorizationTask?.value
        try? await notifier.notify(event, previous: previous, current: snapshot, source: source)
        notificationState = await notifier.authorizationStatus()
      }
    }

    if source == .codex {
      if preferences.grants, let alert = ResetCreditGrantPolicy.alert(previous: previous, current: snapshot) {
        Task {
          await notificationAuthorizationTask?.value
          try? await notifier.notify(alert)
          notificationState = await notifier.authorizationStatus()
        }
      }

      handledResetExpiryAlerts = handledResetExpiryAlerts.filter { $0.expiry > snapshot.checkedAt }
      if let alert = ResetCreditExpiryPolicy.alert(
        resetCredits: snapshot.resetCredits,
        now: snapshot.checkedAt, preferences: preferences
      ), handledResetExpiryAlerts.insert(alert).inserted {
        let availableCount = snapshot.resetCredits?.availableCount ?? 0
        Task {
          await notificationAuthorizationTask?.value
          do {
            try await notifier.notify(alert, availableCount: availableCount)
          } catch {
            handledResetExpiryAlerts.remove(alert)
          }
          notificationState = await notifier.authorizationStatus()
        }
      }
    }

    let storedBaseline = source == .codex
      ? snapshot.withResetCredits(snapshot.resetCredits ?? previous?.resetCredits)
      : snapshot
    previousSnapshotsBySource[source] = storedBaseline
    lastSuccessBySource[source] = snapshot.checkedAt
    statesBySource[source] = .ready(snapshot)
    syncPublishedState()
  }

  private func updateSourcePath(_ path: String, for source: QuotaSourceID) {
    guard sourcePathsBySource[source] != path else { return }
    sourcePathsBySource[source] = path
    syncPublishedState()
  }

  private func updateRefreshingFlag() {
    let next = codexRefreshing || antigravityRefreshing
    if isRefreshing != next {
      isRefreshing = next
    }
  }

  private func syncPublishedState() {
    let ordered = activeOrderedSources
    let nextEntries = ordered.map { source in
      QuotaSourceEntry(
        id: source,
        state: statesBySource[source] ?? .idle,
        sourcePath: sourcePathsBySource[source] ?? "Resolving",
        lastSuccess: lastSuccessBySource[source]
      )
    }
    if sourceEntries != nextEntries {
      sourceEntries = nextEntries
    }

    let nextState: MonitorState
    let nextSourcePath: String
    let nextError: String?

    if ordered.count == 1, let only = ordered.first {
      let entryState = statesBySource[only] ?? .idle
      nextState = entryState.toMonitorState
      nextSourcePath = sourcePathsBySource[only] ?? "Resolving"
      nextError = entryState.errorMessage
    } else {
      let readySnapshots = nextEntries.compactMap { $0.state.snapshot }
      if let tightest = Self.tightestEntry(in: nextEntries)?.state.snapshot {
        nextState = .ready(tightest)
      } else if nextEntries.contains(where: { if case .loading = $0.state { return true }; return false }) {
        nextState = .loading
      } else if let firstError = nextEntries.compactMap({ $0.state.errorMessage }).first {
        nextState = .failed(firstError)
      } else if let anyReady = readySnapshots.first {
        nextState = .ready(anyReady)
      } else {
        nextState = .idle
      }
      nextSourcePath = nextEntries.map { "\($0.displayName): \(DisplayFormatters.sourceLabel($0.sourcePath))" }
        .joined(separator: " · ")
      nextError = nextEntries.compactMap { $0.state.errorMessage }.first
    }

    if state != nextState { state = nextState }
    if sourcePath != nextSourcePath { sourcePath = nextSourcePath }
    if lastError != nextError { lastError = nextError }
  }

  nonisolated static func tightestEntry(in entries: [QuotaSourceEntry]) -> QuotaSourceEntry? {
    let live = entries.filter { $0.state.snapshot != nil }
    guard !live.isEmpty else { return nil }
    let blocked = live.filter(\.isShortWindowBlocking)
    let pool = blocked.isEmpty ? live : blocked
    return pool.min { lhs, rhs in
      guard let lSnap = lhs.state.snapshot, let rSnap = rhs.state.snapshot else { return false }
      return lSnap.remainingPercent < rSnap.remainingPercent
    }
  }
}

enum RefreshTrigger {
  case wake
  case startup
  case manual
  case scheduled
  case update
  case popoverOpen
}

enum MonitorError: LocalizedError {
  case codexNotFound
  case clientUnavailable
  case appServerReadFailed(String)

  var errorDescription: String? {
    switch self {
    case .codexNotFound:
      return "Codex was not found. Install Codex.app or add codex to PATH."
    case .clientUnavailable:
      return "Codex app-server client was not ready."
    case let .appServerReadFailed(message):
      return "Codex app-server did not return live limits: \(message)"
    }
  }
}
