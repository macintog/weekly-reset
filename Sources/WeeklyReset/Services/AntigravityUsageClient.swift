import Darwin
import Foundation

enum AntigravityUsageError: LocalizedError, Equatable, Sendable {
  case executableNotFound
  case signedOut(String)
  case unsupportedPlan(String)
  case missingGeminiWeeklyBucket
  case invalidResponse(String)
  case commandTimedOut
  case commandFailed(status: Int32, message: String)

  var isSignedOut: Bool {
    if case .signedOut = self { return true }
    return false
  }

  var errorDescription: String? {
    switch self {
    case .executableNotFound:
      return "Antigravity CLI (agy) was not found. Install agy and sign in with agy login."
    case let .signedOut(detail):
      return detail.isEmpty ? "Signed out of Antigravity. Run agy login." : detail
    case let .unsupportedPlan(detail):
      return detail
    case .missingGeminiWeeklyBucket:
      return "Antigravity did not return a Gemini weekly quota bucket for this account."
    case let .invalidResponse(detail):
      return "Antigravity usage response could not be parsed: \(detail)"
    case .commandTimedOut:
      return "Timed out waiting for agy usage."
    case let .commandFailed(status, message):
      if message.isEmpty {
        return "agy usage exited with status \(status)."
      }
      return "agy usage exited with status \(status): \(message)"
    }
  }
}

struct AntigravityCommandResult: Equatable, Sendable {
  let exitCode: Int32
  let stdout: String
  let stderr: String
  let timedOut: Bool
}

enum AntigravityUsageParser {
  private struct RootPayload: Decodable {
    let status: String?
    let error: String?
    let response: String?
    let command: CommandPayload?
    let data: UsageDataPayload?
    let groups: [UsageGroupPayload]?
  }

  private struct CommandPayload: Decodable {
    let name: String?
    let data: UsageDataPayload?
  }

  private struct UsageDataPayload: Decodable {
    let description: String?
    let groups: [UsageGroupPayload]?
  }

  private struct UsageGroupPayload: Decodable {
    let name: String?
    let description: String?
    let buckets: [UsageBucketPayload]?
  }

  private struct UsageBucketPayload: Decodable {
    let id: String?
    let name: String?
    let window: String?
    let remainingFraction: Double?
    let resetTime: String?

    private enum CodingKeys: String, CodingKey {
      case id
      case name
      case window
      case remainingFraction = "remaining_fraction"
      case resetTime = "reset_time"
    }
  }

  static func parse(
    data: Data,
    checkedAt: Date = Date(),
    sourcePath: String,
    accountIdentity: String? = nil
  ) throws -> RateLimitSnapshot {
    let payload: RootPayload
    do {
      payload = try JSONDecoder().decode(RootPayload.self, from: data)
    } catch {
      throw AntigravityUsageError.invalidResponse(error.localizedDescription)
    }

    if let status = payload.status?.uppercased(), status != "SUCCESS" {
      let detail = (payload.error ?? payload.response ?? status)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if looksSignedOut(detail) {
        throw AntigravityUsageError.signedOut("Signed out of Antigravity. Run agy login.")
      }
      throw AntigravityUsageError.invalidResponse(detail)
    }

    let groups = payload.command?.data?.groups ?? payload.data?.groups ?? payload.groups
    guard let groups, !groups.isEmpty else {
      let detail = (payload.response ?? payload.command?.data?.description ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if looksSignedOut(detail) {
        throw AntigravityUsageError.signedOut("Signed out of Antigravity. Run agy login.")
      }
      if !detail.isEmpty {
        throw AntigravityUsageError.unsupportedPlan(detail)
      }
      throw AntigravityUsageError.missingGeminiWeeklyBucket
    }

    let allBuckets = groups.flatMap { $0.buckets ?? [] }
    let geminiGroup = selectGeminiGroup(in: groups)
    let geminiGroupBuckets = geminiGroup?.buckets ?? []

    guard let weeklyBucket = selectWeeklyBucket(allBuckets: allBuckets, geminiGroupBuckets: geminiGroupBuckets),
          let rawWeeklyRemaining = weeklyBucket.remainingFraction,
          rawWeeklyRemaining.isFinite,
          let resetTimeString = weeklyBucket.resetTime,
          let weeklyResetDate = parseISO8601(resetTimeString) else {
      throw AntigravityUsageError.missingGeminiWeeklyBucket
    }

    let weeklyRemaining = min(100, max(0, rawWeeklyRemaining * 100))
    let shortSnapshot = selectShortBucket(allBuckets: allBuckets, geminiGroupBuckets: geminiGroupBuckets).flatMap { bucket -> ShortLimitSnapshot? in
      guard let fraction = bucket.remainingFraction, fraction.isFinite else { return nil }
      let remaining = min(100, max(0, fraction * 100))
      return ShortLimitSnapshot(
        usedPercent: max(0, 100 - remaining),
        remainingPercent: remaining,
        windowDurationMins: RateLimitBucket.fiveHourDurationMins,
        resetsAt: bucket.resetTime.flatMap(parseISO8601)
      )
    }

    return RateLimitSnapshot(
      limitId: weeklyBucket.id ?? "gemini-weekly",
      limitName: "Antigravity",
      usedPercent: max(0, 100 - weeklyRemaining),
      remainingPercent: weeklyRemaining,
      windowDurationMins: RateLimitBucket.weeklyDurationMins,
      resetsAt: weeklyResetDate,
      checkedAt: checkedAt,
      planType: nil,
      sourcePath: sourcePath,
      resetCredits: nil,
      shortWindow: shortSnapshot,
      credits: nil,
      ordinaryUsageAllowed: nil,
      spendControlReached: nil,
      rateLimitReachedType: nil,
      accountIdentity: accountIdentity
    )
  }

  static func parseAccountIdentity(fromLoginStatus output: String) -> String? {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let lowered = trimmed.lowercased()
    guard let range = lowered.range(of: "signed in as ") else { return nil }
    let tail = trimmed[range.upperBound...]
    let token = tail.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" }).first
    guard let email = token.map(String.init), !email.isEmpty else { return nil }
    return email.trimmingCharacters(in: CharacterSet(charactersIn: ".,;"))
  }

  static func looksSignedOut(_ text: String) -> Bool {
    let lowered = text.lowercased()
    return lowered.contains("not signed in")
      || lowered.contains("not logged in")
      || lowered.contains("agy login")
      || lowered.contains("unauthenticated")
      || lowered.contains("login required")
      || lowered.contains("sign in required")
  }

  private static func selectGeminiGroup(in groups: [UsageGroupPayload]) -> UsageGroupPayload? {
    if let byBucketId = groups.first(where: { group in
      (group.buckets ?? []).contains(where: { ($0.id ?? "").lowercased() == "gemini-weekly" })
    }) {
      return byBucketId
    }
    return groups.first(where: { group in
      let name = (group.name ?? "").lowercased()
      return name.contains("gemini") && !name.contains("claude")
    })
  }

  private static func selectWeeklyBucket(
    allBuckets: [UsageBucketPayload],
    geminiGroupBuckets: [UsageBucketPayload]
  ) -> UsageBucketPayload? {
    if let exact = allBuckets.first(where: { ($0.id ?? "").lowercased() == "gemini-weekly" }) {
      return exact
    }
    return geminiGroupBuckets.first(where: { bucket in
      let id = (bucket.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard id.isEmpty else { return false }
      return (bucket.window ?? "").lowercased() == "weekly"
    })
  }

  private static func selectShortBucket(
    allBuckets: [UsageBucketPayload],
    geminiGroupBuckets: [UsageBucketPayload]
  ) -> UsageBucketPayload? {
    if let exact = allBuckets.first(where: { ($0.id ?? "").lowercased() == "gemini-5h" }) {
      return exact
    }
    return geminiGroupBuckets.first(where: { bucket in
      let id = (bucket.id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard id.isEmpty else { return false }
      return (bucket.window ?? "").lowercased() == "5h"
    })
  }

  static func parseISO8601(_ value: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: value) {
      return date
    }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: value)
  }
}

actor AntigravityUsageClient {
  typealias CommandRunner = @Sendable (URL, [String], TimeInterval) async -> AntigravityCommandResult

  private let executablePath: String
  private let requestTimeout: TimeInterval
  private let loginStatusTimeout: TimeInterval
  private let runner: CommandRunner
  private var cachedAccountIdentity: String?
  private var hasResolvedAccountIdentity = false

  init(
    executablePath: String,
    requestTimeout: TimeInterval = 15,
    loginStatusTimeout: TimeInterval = 5,
    runner: @escaping CommandRunner = { await AntigravityUsageClient.runCommand(executableURL: $0, arguments: $1, timeout: $2) }
  ) {
    self.executablePath = executablePath
    self.requestTimeout = requestTimeout
    self.loginStatusTimeout = loginStatusTimeout
    self.runner = runner
  }

  func resetAccountCache() {
    cachedAccountIdentity = nil
    hasResolvedAccountIdentity = false
  }

  func readUsage(checkedAt: Date = Date(), refreshIdentity: Bool = false) async throws -> RateLimitSnapshot {
    let url = URL(fileURLWithPath: executablePath)
    let result = await runner(url, ["usage", "--json"], requestTimeout)

    if result.timedOut {
      throw AntigravityUsageError.commandTimedOut
    }

    if result.exitCode != 0 {
      let combined = [result.stderr, result.stdout]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: " ")

      if AntigravityUsageParser.looksSignedOut(combined) {
        cachedAccountIdentity = nil
        hasResolvedAccountIdentity = false
        throw AntigravityUsageError.signedOut("Signed out of Antigravity. Run agy login.")
      }

      if result.exitCode > 0 {
        let loginCheck = await runner(url, ["login", "--status"], loginStatusTimeout)
        let loginText = [loginCheck.stderr, loginCheck.stdout]
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
          .joined(separator: " ")
        let confirmedLogout = !loginCheck.timedOut
          && loginCheck.exitCode > 0
          && (AntigravityUsageParser.looksSignedOut(loginText)
              || (loginCheck.exitCode == 1 && loginText.isEmpty))
        if confirmedLogout {
          cachedAccountIdentity = nil
          hasResolvedAccountIdentity = false
          throw AntigravityUsageError.signedOut("Signed out of Antigravity. Run agy login.")
        }
      }

      throw AntigravityUsageError.commandFailed(status: result.exitCode, message: combined)
    }

    let trimmedStdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let data = trimmedStdout.data(using: .utf8), !data.isEmpty else {
      throw AntigravityUsageError.invalidResponse("Empty output from agy usage.")
    }

    let loginResult = await runner(url, ["login", "--status"], loginStatusTimeout)
    if !loginResult.timedOut && loginResult.exitCode == 0 {
      cachedAccountIdentity = AntigravityUsageParser.parseAccountIdentity(fromLoginStatus: loginResult.stdout)
      hasResolvedAccountIdentity = true
    } else if refreshIdentity {
      cachedAccountIdentity = nil
      hasResolvedAccountIdentity = false
    }

    return try AntigravityUsageParser.parse(
      data: data,
      checkedAt: checkedAt,
      sourcePath: executablePath,
      accountIdentity: cachedAccountIdentity
    )
  }

  static func runCommand(
    executableURL: URL,
    arguments: [String],
    timeout: TimeInterval
  ) async -> AntigravityCommandResult {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice

        let handles = [stdoutPipe.fileHandleForReading, stderrPipe.fileHandleForReading]
        defer { handles.forEach { $0.closeFile() } }
        for handle in handles {
          let fd = handle.fileDescriptor
          let flags = fcntl(fd, F_GETFL)
          guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            continuation.resume(returning: AntigravityCommandResult(exitCode: -1, stdout: "", stderr: "Failed to configure pipes", timedOut: false))
            return
          }
        }

        do {
          try process.run()
        } catch {
          continuation.resume(returning: AntigravityCommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription, timedOut: false))
          return
        }

        let boundedTimeout = timeout.isFinite ? min(60, max(0.05, timeout)) : 15
        let deadline = ProcessInfo.processInfo.systemUptime + boundedTimeout
        var stdoutData = Data()
        var stderrData = Data()
        let maxStdout = 262_144
        let maxStderr = 32_768
        var openStreams = [true, true]
        var buffer = [UInt8](repeating: 0, count: 16_384)

        func drain() {
          for (index, handle) in handles.enumerated() where openStreams[index] {
            for _ in 0..<4 {
              let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
              guard count > 0 else {
                if count == 0 || (errno != EAGAIN && errno != EINTR) {
                  openStreams[index] = false
                }
                break
              }
              if index == 0 {
                if stdoutData.count < maxStdout {
                  stdoutData.append(contentsOf: buffer.prefix(min(count, maxStdout - stdoutData.count)))
                }
              } else if stderrData.count < maxStderr {
                stderrData.append(contentsOf: buffer.prefix(min(count, maxStderr - stderrData.count)))
              }
            }
          }
        }

        while true {
          drain()
          if !process.isRunning {
            drain()
            continuation.resume(returning: AntigravityCommandResult(
              exitCode: process.terminationStatus,
              stdout: String(data: stdoutData, encoding: .utf8) ?? "",
              stderr: String(data: stderrData, encoding: .utf8) ?? "",
              timedOut: false
            ))
            return
          }
          if ProcessInfo.processInfo.systemUptime >= deadline {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            continuation.resume(returning: AntigravityCommandResult(
              exitCode: -1,
              stdout: String(data: stdoutData, encoding: .utf8) ?? "",
              stderr: String(data: stderrData, encoding: .utf8) ?? "",
              timedOut: true
            ))
            return
          }
          var descriptors = handles.enumerated().compactMap { index, handle in
            openStreams[index]
              ? pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
              : nil
          }
          _ = poll(&descriptors, nfds_t(descriptors.count), 25)
        }
      }
    }
  }
}
