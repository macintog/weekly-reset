import AppKit
import SwiftUI
import XCTest
@testable import WeeklyReset

final class AntigravityAndMultiSourceTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_047_000)

  private let sampleAgyJSON = """
  {
    "conversation_id": "",
    "status": "SUCCESS",
    "command": {
      "name": "usage",
      "data": {
        "groups": [
          {
            "name": "Gemini Models",
            "buckets": [
              {
                "id": "gemini-weekly",
                "name": "Weekly Limit Remaining",
                "window": "weekly",
                "remaining_fraction": 0.8675805926322937,
                "reset_time": "2026-12-28T22:09:33Z"
              },
              {
                "id": "gemini-5h",
                "name": "Five Hour Limit Remaining",
                "window": "5h",
                "remaining_fraction": 0.8485873341560364,
                "reset_time": "2026-12-23T18:39:37Z"
              }
            ]
          },
          {
            "name": "Claude and GPT models",
            "buckets": [
              {
                "id": "3p-weekly",
                "name": "Weekly Limit Remaining",
                "window": "weekly",
                "remaining_fraction": 0.1123,
                "reset_time": "2026-12-28T16:41:22Z"
              },
              {
                "id": "3p-5h",
                "name": "Five Hour Limit Remaining",
                "window": "5h",
                "remaining_fraction": 0.5516,
                "reset_time": "2026-12-23T19:10:50Z"
              }
            ]
          }
        ]
      }
    }
  }
  """

  func testAntigravityParserExtractsOnlyGeminiPrimaryAndIgnores3p() throws {
    let snapshot = try AntigravityUsageParser.parse(
      data: Data(sampleAgyJSON.utf8),
      checkedAt: now,
      sourcePath: "/usr/local/bin/agy",
      accountIdentity: "user@example.com"
    )

    XCTAssertEqual(snapshot.limitId, "gemini-weekly")
    XCTAssertEqual(snapshot.limitName, "Antigravity")
    XCTAssertEqual(snapshot.remainingPercent, 86.758, accuracy: 0.01)
    XCTAssertEqual(snapshot.usedPercent, 13.242, accuracy: 0.01)
    XCTAssertEqual(snapshot.windowDurationMins, 10_080)
    XCTAssertEqual(snapshot.shortWindow?.remainingPercent ?? -1, 84.859, accuracy: 0.01)
    XCTAssertEqual(snapshot.shortWindow?.windowDurationMins, 300)
    XCTAssertNil(snapshot.resetCredits)
    XCTAssertNil(snapshot.credits)
    XCTAssertEqual(snapshot.accountIdentity, "user@example.com")
  }

  func testAntigravityParserHandlesWeeklyOnlyAndRejectsNonQuotaPlans() throws {
    let weeklyOnly = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {
                  "id": "gemini-weekly",
                  "window": "weekly",
                  "remaining_fraction": 0.42,
                  "reset_time": "2026-12-28T22:09:33Z"
                }
              ]
            }
          ]
        }
      }
    }
    """
    let parsed = try AntigravityUsageParser.parse(
      data: Data(weeklyOnly.utf8),
      checkedAt: now,
      sourcePath: "Fixture"
    )
    XCTAssertEqual(parsed.remainingPercent, 42, accuracy: 0.001)
    XCTAssertNil(parsed.shortWindow)

    let only3p = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Claude and GPT models",
              "buckets": [
                {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.11, "reset_time": "2026-12-28T16:41:22Z"}
              ]
            }
          ]
        }
      }
    }
    """
    XCTAssertThrowsError(try AntigravityUsageParser.parse(data: Data(only3p.utf8), checkedAt: now, sourcePath: "Fixture")) { error in
      XCTAssertEqual(error as? AntigravityUsageError, .missingGeminiWeeklyBucket)
    }

    let workspacePAYG = #"{"status":"SUCCESS","response":"Workspace AI Credits active","command":{"name":"usage","data":{"groups":[]}}}"#
    XCTAssertThrowsError(try AntigravityUsageParser.parse(data: Data(workspacePAYG.utf8), checkedAt: now, sourcePath: "Fixture")) { error in
      guard case .unsupportedPlan? = error as? AntigravityUsageError else {
        return XCTFail("Expected unsupportedPlan, got \(error)")
      }
    }

    XCTAssertEqual(
      AntigravityUsageParser.parseAccountIdentity(fromLoginStatus: "Signed in as dev@example.com (Google OAuth)."),
      "dev@example.com"
    )
  }

  @MainActor
  func testMultiBarPresentationUses2x3FractionalTightestBarePercentAndOrder() throws {
    _ = NSApplication.shared
    XCTAssertEqual(MenuBarMultiLimitPresentation.fractionalSteps9(forRemainingPercent: 0), 0)
    XCTAssertEqual(MenuBarMultiLimitPresentation.fractionalSteps9(forRemainingPercent: 0.5), 1)
    XCTAssertEqual(MenuBarMultiLimitPresentation.fractionalSteps9(forRemainingPercent: 21), 2)
    XCTAssertEqual(MenuBarMultiLimitPresentation.fractionalSteps9(forRemainingPercent: 34), 4)
    XCTAssertEqual(MenuBarMultiLimitPresentation.fractionalSteps9(forRemainingPercent: 67), 7)
    XCTAssertEqual(MenuBarMultiLimitPresentation.fractionalSteps9(forRemainingPercent: 100), 9)

    let agySnap = makeSnapshot(id: "gemini-weekly", remaining: 87, shortRemaining: 85)
    let codexSnap = makeSnapshot(id: "codex", remaining: 14, shortRemaining: 72)

    let entries = [
      QuotaSourceEntry(id: .antigravity, state: .ready(agySnap), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(codexSnap), sourcePath: "/codex", lastSuccess: now)
    ]

    let presentation = MenuBarMultiLimitPresentation(entries: entries)
    XCTAssertEqual(presentation.rows.map(\.source), [.antigravity, .codex])
    XCTAssertEqual(presentation.rows[0].band, .healthy)
    XCTAssertEqual(presentation.rows[1].band, .caution)
    XCTAssertEqual(presentation.tightestPercentText, "14%")
    XCTAssertFalse(presentation.tightestPercentText?.contains("C") ?? true)
    XCTAssertFalse(presentation.tightestPercentText?.contains("A") ?? true)

    let glyph = MenuBarMultiGlyphImage.image(for: presentation)
    XCTAssertEqual(glyph.size, NSSize(width: 18, height: 18))
    XCTAssertFalse(glyph.isTemplate)
    XCTAssertTrue(glyph === MenuBarMultiGlyphImage.image(for: presentation))

    // Healthy both -> template monochrome
    let healthyEntries = [
      QuotaSourceEntry(id: .antigravity, state: .ready(makeSnapshot(id: "gemini-weekly", remaining: 87)), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(makeSnapshot(id: "codex", remaining: 64)), sourcePath: "/codex", lastSuccess: now)
    ]
    XCTAssertTrue(MenuBarMultiGlyphImage.image(for: MenuBarMultiLimitPresentation(entries: healthyEntries)).isTemplate)

    // 5-hour blocked pool wins tightest even with higher weekly %
    let blockedAgy = makeSnapshot(id: "gemini-weekly", remaining: 80, shortRemaining: 0)
    let blockedEntries = [
      QuotaSourceEntry(id: .antigravity, state: .ready(blockedAgy), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(makeSnapshot(id: "codex", remaining: 50, shortRemaining: 50)), sourcePath: "/codex", lastSuccess: now)
    ]
    let blockedPresentation = MenuBarMultiLimitPresentation(entries: blockedEntries)
    XCTAssertEqual(blockedPresentation.rows[0].band, .alarm)
    XCTAssertEqual(blockedPresentation.rows[1].band, .healthy)
    XCTAssertEqual(blockedPresentation.tightestPercentText, "80%")
  }

  func testLegacyPreferencesDecodeWithoutBreakingExistingCodexUsers() throws {
    let legacyJSON = """
    {
      "display": "Both",
      "low": 25,
      "critical": 10,
      "alertLow": true,
      "alertCritical": true,
      "exhausted": true,
      "restored": true,
      "grants": true,
      "oneDay": true,
      "oneHour": false,
      "sound": false
    }
    """
    let decoded = try JSONDecoder().decode(Preferences.self, from: Data(legacyJSON.utf8))
    XCTAssertEqual(decoded.display, .both)
    XCTAssertEqual(decoded.low, 25)
    XCTAssertTrue(decoded.codexEnabled)
    XCTAssertFalse(decoded.antigravityEnabled)
    XCTAssertFalse(decoded.hasExplicitSourceSelection)
    XCTAssertEqual(decoded.sourceOrder, .antigravityFirst)
  }

  @MainActor
  func testMonitorSupportsAntigravityOnlyBothPartialFailureAndAccountSwitch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let agyFixture = dir.appendingPathComponent("agy.json")
    try sampleAgyJSON.write(to: agyFixture, atomically: true, encoding: .utf8)

    let codexFixture = dir.appendingPathComponent("codex.json")
    let codexJSON = """
    {
      "rateLimitsByLimitId": {
        "codex": {
          "limitId": "codex",
          "primary": { "usedPercent": 28, "windowDurationMins": 300, "resetsAt": 1798052239 },
          "secondary": { "usedPercent": 36, "windowDurationMins": 10080, "resetsAt": 1798325668 }
        }
      }
    }
    """
    try codexJSON.write(to: codexFixture, atomically: true, encoding: .utf8)

    // 1. Antigravity-only fixture -> N = 1, zero Codex entries
    let agyOnlyMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil,
        fixturePath: nil,
        notificationOverride: .authorized,
        pollInterval: 300,
        disableCodexFallbacks: true,
        antigravityFixturePath: agyFixture.path,
        disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      notifier: FixedNotificationService(state: .authorized)
    )
    agyOnlyMonitor.start()
    try await waitUntil { agyOnlyMonitor.sourceEntries.first?.state.snapshot != nil }
    XCTAssertEqual(agyOnlyMonitor.sourceEntries.map(\.id), [.antigravity])
    XCTAssertEqual(agyOnlyMonitor.sourceEntries[0].state.snapshot?.remainingPercent ?? 0, 86.758, accuracy: 0.01)

    // 2. Both fixtures -> N = 2, Antigravity on top by default, toggleable to Codex first
    let bothMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil,
        fixturePath: codexFixture.path,
        notificationOverride: .authorized,
        pollInterval: 300,
        disableCodexFallbacks: true,
        antigravityFixturePath: agyFixture.path,
        disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      notifier: FixedNotificationService(state: .authorized)
    )
    bothMonitor.start()
    try await waitUntil {
      bothMonitor.sourceEntries.count == 2 && bothMonitor.sourceEntries.allSatisfy { $0.state.snapshot != nil }
    }
    XCTAssertEqual(bothMonitor.sourceEntries.map(\.id), [.antigravity, .codex])
    bothMonitor.preferences.sourceOrder = .codexFirst
    XCTAssertEqual(bothMonitor.sourceEntries.map(\.id), [.codex, .antigravity])

    // 3. Partial failure + account-switch baseline isolation via fake command runner
    let spyNotifier = RecordingNotificationService()
    let fakeAgyBin = dir.appendingPathComponent("agy")
    try "#!/bin/sh\nexit 0\n".write(to: fakeAgyBin, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgyBin.path)

    let runnerState = FakeAgyRunnerState(responses: [
      // First fetch: 10% remaining on account A
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.10), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com (Google OAuth).", stderr: "", timedOut: false)),
      // Second fetch: switched to account B with 90% remaining -> must NOT notify quotaIncreased
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.90), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as b@example.com (Google OAuth).", stderr: "", timedOut: false)),
      // Third fetch: same account B drops to 15% -> MUST notify lowQuota with source .antigravity
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.15), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as b@example.com (Google OAuth).", stderr: "", timedOut: false)),
      // Fourth fetch: signed out -> keeps lastKnown 15% and transitions to .signedOut without losing Codex
      (usage: AntigravityCommandResult(exitCode: 1, stdout: "", stderr: "Not signed in. Run agy login.", timedOut: false),
       login: AntigravityCommandResult(exitCode: 1, stdout: "", stderr: "Not signed in", timedOut: false))
    ])

    let liveBoth = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil,
        fixturePath: codexFixture.path,
        notificationOverride: nil,
        pollInterval: 300,
        disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgyBin.path,
        disableAntigravityFallbacks: true,
        forcedSources: [.antigravity, .codex]
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgyBin.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in
        await runnerState.handle(args: args)
      },
      notifier: spyNotifier
    )

    liveBoth.start()
    try await waitUntil {
      liveBoth.sourceEntries.first(where: { $0.id == .antigravity })?.state.snapshot?.remainingPercent == 10
    }
    liveBoth.refreshNow()
    try await waitUntil {
      liveBoth.sourceEntries.first(where: { $0.id == .antigravity })?.state.snapshot?.remainingPercent == 90
    }
    // Account switch must not emit a quotaIncreased alert
    let eventsAfterSwitch = await spyNotifier.events()
    XCTAssertTrue(eventsAfterSwitch.isEmpty)

    liveBoth.refreshNow()
    try await waitUntil {
      liveBoth.sourceEntries.first(where: { $0.id == .antigravity })?.state.snapshot?.remainingPercent == 15
    }
    try await waitUntil {
      await !spyNotifier.events().isEmpty
    }
    let eventsAfterDrop = await spyNotifier.events()
    XCTAssertEqual(eventsAfterDrop.first?.0, .lowQuota)
    XCTAssertEqual(eventsAfterDrop.first?.1, .antigravity)

    liveBoth.refreshNow()
    try await waitUntil {
      liveBoth.sourceEntries.first(where: { $0.id == .antigravity })?.state.isSignedOut == true
    }
    let agyEntry = try XCTUnwrap(liveBoth.sourceEntries.first(where: { $0.id == .antigravity }))
    let codexEntry = try XCTUnwrap(liveBoth.sourceEntries.first(where: { $0.id == .codex }))
    XCTAssertEqual(agyEntry.state.displaySnapshot?.remainingPercent ?? -1, 15, accuracy: 0.01)
    XCTAssertNotNil(codexEntry.state.snapshot, "Codex must stay live when Antigravity signs out")
  }

  @MainActor
  func testMultiSourcePopoverMeasuresAt386AndStaysHeightStable() async throws {
    _ = NSApplication.shared
    let agySnap = makeSnapshot(id: "gemini-weekly", remaining: 87, shortRemaining: 85)
    let codexSnap = RateLimitSnapshot(
      limitId: "codex", limitName: nil, usedPercent: 36, remainingPercent: 64,
      windowDurationMins: 10_080, resetsAt: now.addingTimeInterval(302_400),
      checkedAt: now, planType: "plus", sourcePath: "Fixture",
      resetCredits: RateLimitResetCredits(availableCount: 2, credits: nil),
      shortWindow: ShortLimitSnapshot(usedPercent: 28, remainingPercent: 72, windowDurationMins: 300, resetsAt: now.addingTimeInterval(4_000)),
      credits: RateLimitCredits(hasCredits: true, unlimited: false, balance: "12.5"),
      ordinaryUsageAllowed: true
    )

    let entriesA = [
      QuotaSourceEntry(id: .antigravity, state: .ready(agySnap), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(codexSnap), sourcePath: "/codex", lastSuccess: now)
    ]
    let entriesB = [
      QuotaSourceEntry(id: .antigravity, state: .ready(makeSnapshot(id: "gemini-weekly", remaining: 14, shortRemaining: 50)), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(codexSnap), sourcePath: "/codex", lastSuccess: now)
    ]

    let host = NSHostingView(rootView: MultiSourceOverviewView(
      entries: entriesA, now: now, preferences: Preferences(), onSelect: { _ in }, onRetry: { _ in }
    ).padding(18).frame(width: 386).modifier(PopoverContentMeasurement()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 386, height: 340),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    host.frame.size = host.fittingSize
    host.layoutSubtreeIfNeeded()
    let heightA = host.fittingSize.height
    XCTAssertEqual(host.fittingSize.width, 386, accuracy: 0.5)
    XCTAssertLessThan(heightA, 350)

    host.rootView = MultiSourceOverviewView(
      entries: entriesB, now: now, preferences: Preferences(), onSelect: { _ in }, onRetry: { _ in }
    ).padding(18).frame(width: 386).modifier(PopoverContentMeasurement())
    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    host.frame.size = host.fittingSize
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(host.fittingSize.height, heightA, accuracy: 0.5)
  }

  @MainActor
  func testMultiGlyphZeroPercentKeepsNeutralEmptyOutlines() throws {
    _ = NSApplication.shared
    let emptyEntries = [
      QuotaSourceEntry(id: .antigravity, state: .ready(makeSnapshot(id: "gemini-weekly", remaining: 0)), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(makeSnapshot(id: "codex", remaining: 0)), sourcePath: "/codex", lastSuccess: now)
    ]
    let image = MenuBarMultiGlyphImage.image(for: MenuBarMultiLimitPresentation(entries: emptyEntries))
    let data = try XCTUnwrap(image.tiffRepresentation)
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
    var visible = 0
    var redPixels = 0
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
        if color.alphaComponent > 0.1 { visible += 1 }
        if color.alphaComponent > 0.1,
           color.redComponent > color.greenComponent + 0.2,
           color.redComponent > color.blueComponent + 0.2 {
          redPixels += 1
        }
      }
    }
    XCTAssertGreaterThan(visible, 0)
    XCTAssertEqual(redPixels, 0, "Empty 2x3 outlines must stay neutral")
  }

  @MainActor
  func testPopoverOpenRefreshSkipsFreshAntigravityData() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fakeAgyBin = dir.appendingPathComponent("agy")
    try "#!/bin/sh\nexit 0\n".write(to: fakeAgyBin, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgyBin.path)

    let counter = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.85), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com (Google OAuth).", stderr: "", timedOut: false))
    ])

    var currentTime = now
    let monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: .authorized,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgyBin.path, disableAntigravityFallbacks: true,
        forcedSources: [.antigravity]
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgyBin.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await counter.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      nowProvider: { currentTime }
    )

    monitor.start()
    try await waitUntil { monitor.sourceEntries.first?.state.snapshot != nil }
    let callsAfterStart = await counter.usageCallCount()
    XCTAssertEqual(callsAfterStart, 1)

    // 30s later -> still fresh (<=60s), must skip subprocess spawn
    currentTime = now.addingTimeInterval(30)
    monitor.refreshIfStaleOnPopoverOpen()
    try await Task.sleep(nanoseconds: 80_000_000)
    let callsWhileFresh = await counter.usageCallCount()
    XCTAssertEqual(callsWhileFresh, 1)

    // 90s later -> stale (>60s), triggers one refresh
    currentTime = now.addingTimeInterval(90)
    monitor.refreshIfStaleOnPopoverOpen()
    try await waitUntil { await counter.usageCallCount() == 2 }
  }

  @MainActor
  func testClickingDetailAreaAboveBottomDividerReturnsToOverview() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let agyFixture = dir.appendingPathComponent("agy.json")
    try sampleAgyJSON.write(to: agyFixture, atomically: true, encoding: .utf8)
    let codexFixture = dir.appendingPathComponent("codex.json")
    try """
    {
      "rateLimitsByLimitId": {
        "codex": {
          "limitId": "codex",
          "primary": { "usedPercent": 28, "windowDurationMins": 300, "resetsAt": 1798052239 },
          "secondary": { "usedPercent": 36, "windowDurationMins": 10080, "resetsAt": 1798325668 }
        }
      }
    }
    """.write(to: codexFixture, atomically: true, encoding: .utf8)

    let monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: codexFixture.path,
        notificationOverride: .authorized, pollInterval: 300,
        disableCodexFallbacks: true, antigravityFixturePath: agyFixture.path,
        disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      notifier: FixedNotificationService(state: .authorized)
    )
    monitor.start()
    try await waitUntil {
      monitor.sourceEntries.count == 2 && monitor.sourceEntries.allSatisfy { $0.state.snapshot != nil }
    }

    let updater = AppUpdater(startingUpdater: false)
    let host = NSHostingView(rootView: StatusPopoverView(
      monitor: monitor, updater: updater, initialDetailSource: .antigravity
    ))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 386, height: 420),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
    window.setContentSize(host.fittingSize)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let detailHeight = host.fittingSize.height
    XCTAssertGreaterThan(detailHeight, 330, "Should start on Antigravity detail view")

    // Synthesize a click in the middle of the detail view (well below the back header and above the bottom divider)
    let clickPoint = NSPoint(x: 240, y: detailHeight - 140)
    let hit = try XCTUnwrap(host.hitTest(clickPoint), "Expected a hit-testable view at \(clickPoint)")
    let down = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseDown, location: clickPoint, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1
    ))
    let up = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseUp, location: clickPoint, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime + 0.02, windowNumber: window.windowNumber,
      context: nil, eventNumber: 2, clickCount: 1, pressure: 0
    ))
    hit.mouseDown(with: down)
    hit.mouseUp(with: up)

    try await waitUntil {
      host.frame.size = host.fittingSize
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height < detailHeight - 30
    }
  }

  @MainActor
  func testAuditRegressionsUpgradeSignOutBackoffParserAndPrecedence() async throws {
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let fakeAgyBin = dir.appendingPathComponent("agy")
    try "#!/bin/sh\nexit 0\n".write(to: fakeAgyBin, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgyBin.path)

    // 1. Upgrade with untouched settings (no explicit source selection): auto-detects installed clients
    let suite = "AuditUpgrade." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "SUHasLaunchedBefore")

    let fakeCodexBin = dir.appendingPathComponent("codex")
    try "#!/bin/sh\nexit 0\n".write(to: fakeCodexBin, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCodexBin.path)

    let upgradeCounter = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.8), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com", stderr: "", timedOut: false))
    ])
    let upgradeMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodexBin.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgyBin.path, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodexBin.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgyBin.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await upgradeCounter.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: defaults
    )
    upgradeMonitor.start()
    try await waitUntil { upgradeMonitor.preferences.hasExplicitSourceSelection && upgradeMonitor.sourceEntries.count == 2 }
    XCTAssertTrue(upgradeMonitor.preferences.codexEnabled)
    XCTAssertTrue(upgradeMonitor.preferences.antigravityEnabled)
    XCTAssertFalse(upgradeMonitor.shouldShowAntigravityPrompt)
    XCTAssertEqual(upgradeMonitor.sourceEntries.map(\.id), [.antigravity, .codex])

    // Single-client upgrade (only Codex installed) stays Codex-only without Antigravity
    let codexOnlySuite = "AuditUpgradeCodexOnly." + UUID().uuidString
    let codexOnlyDefaults = try XCTUnwrap(UserDefaults(suiteName: codexOnlySuite))
    defer { codexOnlyDefaults.removePersistentDomain(forName: codexOnlySuite) }
    codexOnlyDefaults.set(true, forKey: "SUHasLaunchedBefore")
    let codexOnlyMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodexBin.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: nil, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodexBin.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: nil, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await upgradeCounter.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: codexOnlyDefaults
    )
    codexOnlyMonitor.start()
    try await waitUntil { codexOnlyMonitor.preferences.hasExplicitSourceSelection }
    XCTAssertTrue(codexOnlyMonitor.preferences.codexEnabled)
    XCTAssertFalse(codexOnlyMonitor.preferences.antigravityEnabled)
    XCTAssertEqual(codexOnlyMonitor.sourceEntries.map(\.id), [.codex])

    // 2. Launch failure (exitCode -1) is transient failed + respects backoff on popover open, NOT signedOut
    var clock = now
    let launchFailCounter = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: -1, stdout: "", stderr: "Failed to launch", timedOut: false),
       login: AntigravityCommandResult(exitCode: -1, stdout: "", stderr: "Failed to launch", timedOut: false))
    ])
    let failMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: .authorized,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgyBin.path, disableAntigravityFallbacks: true,
        forcedSources: [.antigravity]
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgyBin.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await launchFailCounter.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      nowProvider: { clock }
    )
    failMonitor.start()
    try await waitUntil { failMonitor.sourceEntries.first?.state.isUnavailable == true }
    XCTAssertFalse(failMonitor.sourceEntries[0].state.isSignedOut, "Launch error must not be classified as signedOut")
    let callsAfterFail = await launchFailCounter.usageCallCount()
    failMonitor.refreshIfStaleOnPopoverOpen()
    try await Task.sleep(nanoseconds: 80_000_000)
    let callsDuringBackoff = await launchFailCounter.usageCallCount()
    XCTAssertEqual(callsDuringBackoff, callsAfterFail, "Popover open must respect transient backoff")

    // 3. Confirmed signedOut is NOT cleared by didWake or screen wake
    let logoutCounter = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 1, stdout: "", stderr: "Not signed in. Run agy login.", timedOut: false),
       login: AntigravityCommandResult(exitCode: 1, stdout: "", stderr: "Not signed in", timedOut: false))
    ])
    let logoutMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: .authorized,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgyBin.path, disableAntigravityFallbacks: true,
        forcedSources: [.antigravity]
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgyBin.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await logoutCounter.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      nowProvider: { clock }
    )
    logoutMonitor.start()
    try await waitUntil { logoutMonitor.sourceEntries.first?.state.isSignedOut == true }
    let callsAfterLogout = await logoutCounter.usageCallCount()
    await logoutMonitor.didWake()
    logoutMonitor.setScreenAsleep(true)
    logoutMonitor.setScreenAsleep(false)
    try await Task.sleep(nanoseconds: 80_000_000)
    let callsAfterWake = await logoutCounter.usageCallCount()
    XCTAssertEqual(callsAfterWake, callsAfterLogout, "Wake must not retry confirmed signed-out Antigravity")

    // 4. Account switch on stale popover open suppresses false quotaIncreased alert
    let spy = RecordingNotificationService()
    let switchCounter = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.10), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com", stderr: "", timedOut: false)),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.90), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as b@example.com", stderr: "", timedOut: false))
    ])
    let switchMonitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgyBin.path, disableAntigravityFallbacks: true,
        forcedSources: [.antigravity]
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgyBin.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await switchCounter.handle(args: args) },
      notifier: spy,
      nowProvider: { clock }
    )
    switchMonitor.start()
    try await waitUntil { switchMonitor.sourceEntries.first?.state.snapshot?.remainingPercent == 10 }
    clock = now.addingTimeInterval(120)
    switchMonitor.refreshIfStaleOnPopoverOpen()
    try await waitUntil { switchMonitor.sourceEntries.first?.state.snapshot?.remainingPercent == 90 }
    XCTAssertEqual(switchMonitor.sourceEntries.first?.state.snapshot?.accountIdentity, "b@example.com")
    let switchEvents = await spy.events()
    XCTAssertTrue(switchEvents.isEmpty, "Account switch on popover-open refresh must not fire quotaIncreased")

    // 5. Parser rejects unrelated bucket id 'other-weekly'
    let otherBucketJSON = """
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Other","buckets":[{"id":"other-weekly","window":"weekly","remaining_fraction":0.5,"reset_time":"2026-12-28T22:09:33Z"}]}]}}}
    """
    XCTAssertThrowsError(try AntigravityUsageParser.parse(data: Data(otherBucketJSON.utf8), checkedAt: now, sourcePath: "Fixture")) { error in
      XCTAssertEqual(error as? AntigravityUsageError, .missingGeminiWeeklyBucket)
    }

    // 6. Codex workspace restriction with non-exhausted 5h does NOT win tightest over 8% Antigravity
    let restrictedCodex = RateLimitSnapshot(
      limitId: "codex", limitName: nil, usedPercent: 20, remainingPercent: 80,
      windowDurationMins: 10_080, resetsAt: now.addingTimeInterval(300_000),
      checkedAt: now, planType: "team", sourcePath: "Fixture", resetCredits: nil,
      shortWindow: ShortLimitSnapshot(usedPercent: 40, remainingPercent: 60, windowDurationMins: 300, resetsAt: now.addingTimeInterval(3600)),
      credits: nil, ordinaryUsageAllowed: false, spendControlReached: false,
      rateLimitReachedType: "workspace_member_usage_limit_reached"
    )
    let lowAgy = makeSnapshot(id: "gemini-weekly", remaining: 8, shortRemaining: 80)
    let tightPres = MenuBarMultiLimitPresentation(entries: [
      QuotaSourceEntry(id: .antigravity, state: .ready(lowAgy), sourcePath: "/agy", lastSuccess: now),
      QuotaSourceEntry(id: .codex, state: .ready(restrictedCodex), sourcePath: "/codex", lastSuccess: now)
    ])
    XCTAssertEqual(tightPres.tightestPercentText, "8%")

    // 7. Failed-without-history renders distinct dashed bitmap vs ready 0% solid bitmap
    let healthyCodex = QuotaSourceEntry(id: .codex, state: .ready(makeSnapshot(id: "codex", remaining: 70)), sourcePath: "/codex", lastSuccess: now)
    let zeroImg = MenuBarMultiGlyphImage.image(for: MenuBarMultiLimitPresentation(entries: [
      QuotaSourceEntry(id: .antigravity, state: .ready(makeSnapshot(id: "gemini-weekly", remaining: 0)), sourcePath: "/agy", lastSuccess: now),
      healthyCodex
    ]))
    let failedImg = MenuBarMultiGlyphImage.image(for: MenuBarMultiLimitPresentation(entries: [
      QuotaSourceEntry(id: .antigravity, state: .failed(message: "Offline", lastKnown: nil), sourcePath: "/agy", lastSuccess: nil),
      healthyCodex
    ]))
    XCTAssertNotEqual(zeroImg.tiffRepresentation, failedImg.tiffRepresentation)
  }

  private func makeSnapshot(
    id: String,
    remaining: Double,
    shortRemaining: Double? = nil
  ) -> RateLimitSnapshot {
    let short = shortRemaining.map {
      ShortLimitSnapshot(
        usedPercent: 100 - $0,
        remainingPercent: $0,
        windowDurationMins: 300,
        resetsAt: now.addingTimeInterval(3600)
      )
    }
    return RateLimitSnapshot(
      limitId: id,
      limitName: id == "codex" ? nil : "Antigravity",
      usedPercent: 100 - remaining,
      remainingPercent: remaining,
      windowDurationMins: 10_080,
      resetsAt: now.addingTimeInterval(302_400),
      checkedAt: now,
      planType: nil,
      sourcePath: "Fixture",
      resetCredits: nil,
      shortWindow: short
    )
  }

  private func agyJSON(remaining: Double) -> String {
    """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                {"id": "gemini-weekly", "window": "weekly", "remaining_fraction": \(remaining), "reset_time": "2026-12-28T22:09:33Z"}
              ]
            }
          ]
        }
      }
    }
    """
  }

  @MainActor
  func testAutoDetectionRespectsMidFlightSettingsToggleAndTransientLookupFailure() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let fakeCodex = dir.appendingPathComponent("codex")
    let fakeAgy = dir.appendingPathComponent("agy")
    for bin in [fakeCodex, fakeAgy] {
      try "#!/bin/sh\nexit 0\n".write(to: bin, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
    }

    // F1: Explicit Settings change during suspended discovery must not be overwritten.
    let f1Suite = "F1SettingsRace." + UUID().uuidString
    let f1Defaults = try XCTUnwrap(UserDefaults(suiteName: f1Suite))
    defer { f1Defaults.removePersistentDomain(forName: f1Suite) }
    f1Defaults.set(true, forKey: "SUHasLaunchedBefore")

    let gate = AsyncGate()
    let f1Resolver = CodexExecutableResolver(
      commandPathProvider: {
        await gate.wait()
        return fakeCodex.path
      },
      fileIsExecutable: { $0 == fakeCodex.path },
      homeDirectory: dir,
      includeFallbacks: true,
      launchServicesAppURLProvider: { _ in nil },
      runningApplicationURLsProvider: { [] }
    )
    let f1AgyRunner = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.75), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com", stderr: "", timedOut: false))
    ])
    let f1Monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: false,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: f1Resolver,
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await f1AgyRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f1Defaults
    )
    f1Monitor.start()
    try await waitUntil { await gate.isWaiting() }
    f1Monitor.setSourceEnabled(.antigravity, enabled: true)
    f1Monitor.setSourceEnabled(.codex, enabled: false)
    await gate.release()
    try await waitUntil { f1Monitor.codexDetected && f1Monitor.sourceEntries.first?.state.snapshot != nil }
    XCTAssertEqual(f1Monitor.sourceEntries.map(\.id), [.antigravity])
    let savedF1 = Preferences.load(from: f1Defaults)
    XCTAssertFalse(savedF1.codexEnabled)
    XCTAssertTrue(savedF1.antigravityEnabled)
    XCTAssertTrue(savedF1.hasExplicitSourceSelection)

    // F2: Transient nil/inconclusive Codex lookup on upgrade must not permanently disable Codex.
    let f2Suite = "F2TransientLookup." + UUID().uuidString
    let f2Defaults = try XCTUnwrap(UserDefaults(suiteName: f2Suite))
    defer { f2Defaults.removePersistentDomain(forName: f2Suite) }
    f2Defaults.set(true, forKey: "SUHasLaunchedBefore")

    let lookupCount = CounterBox()
    let makeF2Resolver = {
      CodexExecutableResolver(
        commandPathProvider: {
          let n = await lookupCount.next()
          return n == 1 ? nil : fakeCodex.path
        },
        fileIsExecutable: { $0 == fakeCodex.path },
        homeDirectory: dir,
        includeFallbacks: true,
        launchServicesAppURLProvider: { _ in nil },
        runningApplicationURLsProvider: { [] }
      )
    }
    let f2First = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: false,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: makeF2Resolver(),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await f1AgyRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f2Defaults
    )
    f2First.start()
    try await waitUntil { f2First.antigravityDetected && f2First.preferences.antigravityEnabled }
    XCTAssertTrue(f2First.preferences.codexEnabled, "Upgrade launch must not disable Codex when lookup misses")
    XCTAssertFalse(Preferences.load(from: f2Defaults).hasExplicitSourceSelection)

    let f2Second = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: false,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: makeF2Resolver(),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await f1AgyRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f2Defaults
    )
    f2Second.start()
    try await waitUntil { f2Second.preferences.hasExplicitSourceSelection && f2Second.codexDetected }
    XCTAssertTrue(f2Second.preferences.codexEnabled)
    XCTAssertTrue(f2Second.preferences.antigravityEnabled)
    XCTAssertTrue(Preferences.load(from: f2Defaults).hasExplicitSourceSelection)

    // F2b: Fresh install with inconclusive Codex shell lookup must also avoid persisting Antigravity-only.
    let f2FreshSuite = "F2FreshInconclusive." + UUID().uuidString
    let f2FreshDefaults = try XCTUnwrap(UserDefaults(suiteName: f2FreshSuite))
    defer { f2FreshDefaults.removePersistentDomain(forName: f2FreshSuite) }
    let inconclusiveResolver = CodexExecutableResolver(
      commandLookupOutcomeProvider: { .inconclusive },
      fileIsExecutable: { _ in false },
      homeDirectory: dir,
      includeFallbacks: true,
      launchServicesAppURLProvider: { _ in nil },
      runningApplicationURLsProvider: { [] }
    )
    let f2Fresh = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: false,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: inconclusiveResolver,
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await f1AgyRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f2FreshDefaults
    )
    f2Fresh.start()
    try await waitUntil { f2Fresh.antigravityDetected && f2Fresh.preferences.antigravityEnabled }
    XCTAssertTrue(f2Fresh.preferences.codexEnabled)
    XCTAssertFalse(f2Fresh.preferences.hasExplicitSourceSelection)
  }

  @MainActor
  func testOptOutSuppressesBannerAndRapidReEnableRecoversAndSignedOutKeepsBoth() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let fakeCodex = dir.appendingPathComponent("codex")
    let fakeAgy = dir.appendingPathComponent("agy")
    for bin in [fakeCodex, fakeAgy] {
      try "#!/bin/sh\nexit 0\n".write(to: bin, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
    }

    let okRunner = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.7), stderr: "", timedOut: false),
       login: AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com", stderr: "", timedOut: false))
    ])

    // F3a: Disabling Antigravity suppresses the Add banner before and after relaunch.
    let f3Suite = "F3OptOut." + UUID().uuidString
    let f3Defaults = try XCTUnwrap(UserDefaults(suiteName: f3Suite))
    defer { f3Defaults.removePersistentDomain(forName: f3Suite) }
    let f3Monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodex.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodex.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await okRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f3Defaults
    )
    f3Monitor.start()
    try await waitUntil { f3Monitor.preferences.hasExplicitSourceSelection && f3Monitor.preferences.antigravityEnabled }
    f3Monitor.setSourceEnabled(.antigravity, enabled: false)
    XCTAssertFalse(f3Monitor.shouldShowAntigravityPrompt)

    let f3Relaunch = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodex.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodex.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await okRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f3Defaults
    )
    f3Relaunch.start()
    try await waitUntil { f3Relaunch.antigravityDetected }
    XCTAssertFalse(f3Relaunch.shouldShowAntigravityPrompt)

    // F3b: Initially Codex-only install later installing agy still shows the Add banner.
    let f3LaterSuite = "F3LaterAgy." + UUID().uuidString
    let f3LaterDefaults = try XCTUnwrap(UserDefaults(suiteName: f3LaterSuite))
    defer { f3LaterDefaults.removePersistentDomain(forName: f3LaterSuite) }
    let f3CodexOnly = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodex.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: nil, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodex.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: nil, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await okRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f3LaterDefaults
    )
    f3CodexOnly.start()
    try await waitUntil { f3CodexOnly.preferences.hasExplicitSourceSelection }
    XCTAssertFalse(f3CodexOnly.preferences.antigravityEnabled)

    let f3WithNewAgy = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodex.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodex.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await okRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f3LaterDefaults
    )
    f3WithNewAgy.start()
    try await waitUntil { f3WithNewAgy.antigravityDetected }
    XCTAssertTrue(f3WithNewAgy.shouldShowAntigravityPrompt)

    // F4: Toggling Antigravity off and right back on during an in-flight read runs a replacement read.
    let f4Gate = AsyncGate()
    let f4Calls = CounterBox()
    let f4Monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodex.path, fixturePath: nil, notificationOverride: .authorized,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true,
        forcedSources: [.antigravity, .codex]
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodex.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in
        if args.first == "usage" {
          let n = await f4Calls.next()
          if n == 1 {
            await f4Gate.wait()
          }
          return AntigravityCommandResult(exitCode: 0, stdout: self.agyJSON(remaining: 0.65), stderr: "", timedOut: false)
        }
        return AntigravityCommandResult(exitCode: 0, stdout: "Signed in as a@example.com", stderr: "", timedOut: false)
      },
      notifier: FixedNotificationService(state: .authorized)
    )
    f4Monitor.start()
    try await waitUntil { await f4Gate.isWaiting() }
    f4Monitor.setSourceEnabled(.antigravity, enabled: false)
    f4Monitor.setSourceEnabled(.antigravity, enabled: true)
    try await Task.sleep(nanoseconds: 50_000_000)
    await f4Gate.release()
    try await waitUntil {
      f4Monitor.sourceEntries.first(where: { $0.id == .antigravity })?.state.snapshot != nil
    }
    let totalUsageCalls = await f4Calls.current()
    XCTAssertEqual(totalUsageCalls, 2)

    // F5: Signed-out Antigravity on dual-client upgrade keeps both rows and suppresses wake retries.
    let f5Suite = "F5SignedOut." + UUID().uuidString
    let f5Defaults = try XCTUnwrap(UserDefaults(suiteName: f5Suite))
    defer { f5Defaults.removePersistentDomain(forName: f5Suite) }
    f5Defaults.set(true, forKey: "SUHasLaunchedBefore")
    let signedOutRunner = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 1, stdout: "", stderr: "Not signed in. Run agy login.", timedOut: false),
       login: AntigravityCommandResult(exitCode: 1, stdout: "", stderr: "Not signed in", timedOut: false))
    ])
    let f5Monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: fakeCodex.path, fixturePath: nil, notificationOverride: nil,
        pollInterval: 300, disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgy.path, disableAntigravityFallbacks: true
      ),
      resolver: CodexExecutableResolver(configuredPath: fakeCodex.path, includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await signedOutRunner.handle(args: args) },
      notifier: FixedNotificationService(state: .authorized),
      defaults: f5Defaults
    )
    f5Monitor.start()
    try await waitUntil {
      f5Monitor.sourceEntries.count == 2
        && f5Monitor.sourceEntries.first(where: { $0.id == .antigravity })?.state.isSignedOut == true
    }
    let callsBeforeWake = await signedOutRunner.usageCallCount()
    await f5Monitor.didWake()
    let callsAfterWake = await signedOutRunner.usageCallCount()
    XCTAssertEqual(callsAfterWake, callsBeforeWake)
  }

  @MainActor
  func testAntigravityJitterAcrossSlotBoundarySuppressesFalseIncreaseAlert() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agy-jitter-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let fakeAgy = dir.appendingPathComponent("agy")
    try "#!/bin/sh\nexit 0\n".write(to: fakeAgy, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeAgy.path)

    func agyJSON(remaining: Double) -> String {
      """
      {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":\(remaining),"reset_time":"2026-12-28T22:09:33Z"}]}]}}}
      """
    }

    let okLogin = AntigravityCommandResult(exitCode: 0, stdout: "Signed in as user@example.com (Google OAuth).", stderr: "", timedOut: false)
    let runner = FakeAgyRunnerState(responses: [
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.4422), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.4445), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.4422), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.4445), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.99), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 1.00), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.99), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 1.00), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 0.97), stderr: "", timedOut: false), login: okLogin),
      (usage: AntigravityCommandResult(exitCode: 0, stdout: agyJSON(remaining: 1.00), stderr: "", timedOut: false), login: okLogin)
    ])

    let spy = RecordingNotificationService()
    let monitor = LimitMonitor(
      configuration: AppConfiguration(
        configuredCodexPath: nil,
        fixturePath: nil,
        notificationOverride: nil,
        pollInterval: 300,
        disableCodexFallbacks: true,
        configuredAntigravityPath: fakeAgy.path,
        disableAntigravityFallbacks: true,
        forcedSources: [.antigravity]
      ),
      resolver: CodexExecutableResolver(includeFallbacks: false),
      antigravityResolver: AntigravityExecutableResolver(configuredPath: fakeAgy.path, includeFallbacks: false),
      antigravityCommandRunner: { _, args, _ in await runner.handle(args: args) },
      notifier: spy
    )

    monitor.start()
    try await waitUntil {
      abs((monitor.sourceEntries.first?.state.snapshot?.remainingPercent ?? 0) - 44.22) < 0.01
    }

    for expected in [44.45, 44.22, 44.45] {
      monitor.refreshNow()
      try await waitUntil {
        abs((monitor.sourceEntries.first?.state.snapshot?.remainingPercent ?? 0) - expected) < 0.01
      }
    }
    try await Task.sleep(nanoseconds: 50_000_000)
    let eventsAfterJitter = await spy.events()
    XCTAssertTrue(eventsAfterJitter.isEmpty, "Repeated sub-3% upward jitter across 4/9 boundary must not alert")

    monitor.refreshNow()
    try await waitUntil {
      abs((monitor.sourceEntries.first?.state.snapshot?.remainingPercent ?? 0) - 99.0) < 0.01
    }
    try await waitUntil { await spy.events().count == 1 }

    for expected in [100.0, 99.0, 100.0] {
      monitor.refreshNow()
      try await waitUntil {
        abs((monitor.sourceEntries.first?.state.snapshot?.remainingPercent ?? 0) - expected) < 0.01
      }
    }
    try await Task.sleep(nanoseconds: 50_000_000)
    let eventsAfterFullOscillation = await spy.events()
    XCTAssertEqual(eventsAfterFullOscillation.count, 1, "Repeated 99% -> 100% oscillation must not alert")

    monitor.refreshNow()
    try await waitUntil {
      abs((monitor.sourceEntries.first?.state.snapshot?.remainingPercent ?? 0) - 97.0) < 0.01
    }
    monitor.refreshNow()
    try await waitUntil {
      abs((monitor.sourceEntries.first?.state.snapshot?.remainingPercent ?? 0) - 100.0) < 0.01
    }
    try await waitUntil { await spy.events().count == 2 }
    let finalEvents = await spy.events()
    XCTAssertEqual(finalEvents.map(\.0), [.quotaIncreased, .quotaIncreased])
    XCTAssertEqual(finalEvents.map(\.1), [.antigravity, .antigravity])
  }

  @MainActor
  private func waitUntil(timeout: TimeInterval = 5, condition: @escaping () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if await condition() { return }
      try await Task.sleep(nanoseconds: 25_000_000)
    }
    XCTFail("Timed out waiting for condition")
  }
}

private actor AsyncGate {
  private var waiting = false
  private var released = false
  private var continuations: [CheckedContinuation<Void, Never>] = []

  func isWaiting() -> Bool { waiting }

  func wait() async {
    if released { return }
    waiting = true
    await withCheckedContinuation { continuation in
      if released {
        continuation.resume()
      } else {
        continuations.append(continuation)
      }
    }
  }

  func release() {
    released = true
    let pending = continuations
    continuations.removeAll()
    for c in pending { c.resume() }
  }
}

private actor CounterBox {
  private var value = 0
  func next() -> Int {
    value += 1
    return value
  }
  func current() -> Int { value }
}

private actor FakeAgyRunnerState {
  private let responses: [(usage: AntigravityCommandResult, login: AntigravityCommandResult)]
  private var usageIndex = 0

  init(responses: [(usage: AntigravityCommandResult, login: AntigravityCommandResult)]) {
    self.responses = responses
  }

  func usageCallCount() -> Int { usageIndex }

  func handle(args: [String]) -> AntigravityCommandResult {
    if args.first == "usage" {
      let current = responses[min(usageIndex, responses.count - 1)].usage
      usageIndex += 1
      return current
    }
    let idx = max(0, min(usageIndex - 1, responses.count - 1))
    return responses[idx].login
  }
}

private actor RecordingNotificationService: UserNotificationManaging {
  private var recorded: [(LimitNotificationEvent, QuotaSourceID)] = []

  func events() -> [(LimitNotificationEvent, QuotaSourceID)] { recorded }

  nonisolated func sendTest() async throws {}
  nonisolated func authorizationStatus() async -> NotificationPermissionState { .authorized }
  nonisolated func requestAuthorization() async -> NotificationPermissionState { .authorized }
  nonisolated func notify(_ event: LimitNotificationEvent, previous: RateLimitSnapshot, current: RateLimitSnapshot) async throws {
    await append(event, .codex)
  }
  nonisolated func notify(_ event: LimitNotificationEvent, previous: RateLimitSnapshot, current: RateLimitSnapshot, source: QuotaSourceID) async throws {
    await append(event, source)
  }
  nonisolated func notify(_ alert: ResetCreditGrantAlert) async throws {}
  nonisolated func notify(_ alert: ResetCreditExpiryAlert, availableCount: Int) async throws {}

  private func append(_ event: LimitNotificationEvent, _ source: QuotaSourceID) {
    recorded.append((event, source))
  }
}
