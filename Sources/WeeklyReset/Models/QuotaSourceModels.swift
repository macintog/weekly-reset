import Foundation

enum QuotaSourceID: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
  case antigravity
  case codex

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .antigravity:
      return "Antigravity"
    case .codex:
      return "Codex"
    }
  }
}

enum QuotaSourceOrder: String, CaseIterable, Codable, Equatable, Sendable {
  case antigravityFirst = "Antigravity first"
  case codexFirst = "Codex first"

  var sequence: [QuotaSourceID] {
    switch self {
    case .antigravityFirst:
      return [.antigravity, .codex]
    case .codexFirst:
      return [.codex, .antigravity]
    }
  }

  func ordered(_ enabled: Set<QuotaSourceID>) -> [QuotaSourceID] {
    sequence.filter { enabled.contains($0) }
  }
}

enum QuotaSourceState: Equatable, Sendable {
  case idle
  case loading(lastKnown: RateLimitSnapshot? = nil)
  case ready(RateLimitSnapshot)
  case signedOut(message: String, lastKnown: RateLimitSnapshot? = nil)
  case failed(message: String, lastKnown: RateLimitSnapshot? = nil)

  var snapshot: RateLimitSnapshot? {
    guard case let .ready(snapshot) = self else { return nil }
    return snapshot
  }

  var displaySnapshot: RateLimitSnapshot? {
    switch self {
    case .idle:
      return nil
    case let .loading(lastKnown), let .signedOut(_, lastKnown), let .failed(_, lastKnown):
      return lastKnown
    case let .ready(snapshot):
      return snapshot
    }
  }

  var errorMessage: String? {
    switch self {
    case let .signedOut(message, _), let .failed(message, _):
      return message
    case .idle, .loading, .ready:
      return nil
    }
  }

  var isSignedOut: Bool {
    if case .signedOut = self { return true }
    return false
  }

  var isUnavailable: Bool {
    switch self {
    case .signedOut, .failed:
      return true
    case .idle, .loading, .ready:
      return false
    }
  }

  var toMonitorState: MonitorState {
    switch self {
    case .idle:
      return .idle
    case .loading:
      return .loading
    case let .ready(snapshot):
      return .ready(snapshot)
    case let .signedOut(message, _), let .failed(message, _):
      return .failed(message)
    }
  }
}

struct QuotaSourceEntry: Equatable, Identifiable, Sendable {
  let id: QuotaSourceID
  let state: QuotaSourceState
  let sourcePath: String
  let lastSuccess: Date?

  var displayName: String { id.displayName }

  var isShortWindowBlocking: Bool {
    guard let snapshot = state.snapshot,
          snapshot.shortWindow?.isExhausted == true else {
      return false
    }
    guard let usageSource = UsageSourcePresentation.derive(from: snapshot) else {
      return false
    }
    switch usageSource.kind {
    case .blocked, .restricted, .shortWindowExhaustedUnknownSource:
      return true
    case .creditsConfirmed, .creditsProbable:
      return false
    }
  }
}
