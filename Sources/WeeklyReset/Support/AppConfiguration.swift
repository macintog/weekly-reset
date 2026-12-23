import Foundation

struct AppConfiguration: Equatable {
  let configuredCodexPath: String?
  let fixturePath: String?
  let notificationOverride: NotificationPermissionState?
  let pollInterval: TimeInterval
  let disableCodexFallbacks: Bool
  let configuredAntigravityPath: String?
  let antigravityFixturePath: String?
  let disableAntigravityFallbacks: Bool
  let forcedSources: [QuotaSourceID]?

  init(
    configuredCodexPath: String?,
    fixturePath: String?,
    notificationOverride: NotificationPermissionState?,
    pollInterval: TimeInterval,
    disableCodexFallbacks: Bool,
    configuredAntigravityPath: String? = nil,
    antigravityFixturePath: String? = nil,
    disableAntigravityFallbacks: Bool = false,
    forcedSources: [QuotaSourceID]? = nil
  ) {
    self.configuredCodexPath = configuredCodexPath
    self.fixturePath = fixturePath
    self.notificationOverride = notificationOverride
    self.pollInterval = pollInterval
    self.disableCodexFallbacks = disableCodexFallbacks
    self.configuredAntigravityPath = configuredAntigravityPath
    self.antigravityFixturePath = antigravityFixturePath
    self.disableAntigravityFallbacks = disableAntigravityFallbacks
    self.forcedSources = forcedSources
  }

  static func live(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    arguments: [String] = ProcessInfo.processInfo.arguments
  ) -> AppConfiguration {
    let configuredPath = argumentValue("--codex-path", in: arguments)
      ?? environment["WEEKLY_RESET_CODEX_PATH"]
      ?? environment["CODEX_WEEKLY_RESET_CODEX_PATH"]

    let fixturePath = argumentValue("--fixture", in: arguments)
      ?? environment["WEEKLY_RESET_FIXTURE"]
      ?? environment["CODEX_WEEKLY_RESET_FIXTURE"]

    let configuredAntigravityPath = argumentValue("--agy-path", in: arguments)
      ?? environment["WEEKLY_RESET_AGY_PATH"]
      ?? environment["CODEX_WEEKLY_RESET_AGY_PATH"]

    let antigravityFixturePath = argumentValue("--agy-fixture", in: arguments)
      ?? environment["WEEKLY_RESET_AGY_FIXTURE"]
      ?? environment["CODEX_WEEKLY_RESET_AGY_FIXTURE"]

    let notificationState = argumentValue("--notification-state", in: arguments)
      ?? environment["WEEKLY_RESET_NOTIFICATION_STATE"]
      ?? environment["CODEX_WEEKLY_RESET_NOTIFICATION_STATE"]

    let intervalText = argumentValue("--poll-interval", in: arguments)
      ?? environment["WEEKLY_RESET_POLL_INTERVAL"]
      ?? environment["CODEX_WEEKLY_RESET_POLL_INTERVAL"]

    let disableFallbacks = arguments.contains("--disable-codex-fallbacks")
      || environment["WEEKLY_RESET_DISABLE_CODEX_FALLBACKS"] == "1"
      || environment["CODEX_WEEKLY_RESET_DISABLE_CODEX_FALLBACKS"] == "1"

    let disableAntigravityFallbacks = arguments.contains("--disable-agy-fallbacks")
      || environment["WEEKLY_RESET_DISABLE_AGY_FALLBACKS"] == "1"
      || environment["CODEX_WEEKLY_RESET_DISABLE_AGY_FALLBACKS"] == "1"

    let sourcesText = argumentValue("--sources", in: arguments)
      ?? environment["WEEKLY_RESET_SOURCES"]
      ?? environment["CODEX_WEEKLY_RESET_SOURCES"]

    let parsedInterval = intervalText.flatMap(TimeInterval.init) ?? 300
    // Keep the polling sleep representable in nanoseconds and avoid unbounded
    // intervals from malformed environment or command-line values.
    let interval = parsedInterval.isFinite ? min(86_400, max(5, parsedInterval)) : 300

    return AppConfiguration(
      configuredCodexPath: configuredPath?.nonEmpty,
      fixturePath: fixturePath?.nonEmpty,
      notificationOverride: notificationState.flatMap(NotificationPermissionState.init(rawValue:)),
      pollInterval: interval,
      disableCodexFallbacks: disableFallbacks,
      configuredAntigravityPath: configuredAntigravityPath?.nonEmpty,
      antigravityFixturePath: antigravityFixturePath?.nonEmpty,
      disableAntigravityFallbacks: disableAntigravityFallbacks,
      forcedSources: parseForcedSources(sourcesText)
    )
  }

  private static func parseForcedSources(_ raw: String?) -> [QuotaSourceID]? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
      return nil
    }
    switch raw {
    case "both":
      return [.antigravity, .codex]
    case "antigravity", "agy":
      return [.antigravity]
    case "codex":
      return [.codex]
    default:
      let parsed = raw.split(separator: ",").compactMap { token -> QuotaSourceID? in
        switch token.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "antigravity", "agy": return .antigravity
        case "codex": return .codex
        default: return nil
        }
      }
      return parsed.isEmpty ? nil : parsed
    }
  }

  private static func argumentValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name) else {
      return nil
    }
    let valueIndex = arguments.index(after: index)
    guard arguments.indices.contains(valueIndex) else {
      return nil
    }
    return arguments[valueIndex]
  }
}

private extension String {
  var nonEmpty: String? {
    isEmpty ? nil : self
  }
}
