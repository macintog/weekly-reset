import Foundation

struct AntigravityExecutable: Equatable, Sendable {
  let path: String
  let source: String
}

struct AntigravityExecutableResolver {
  var configuredPath: String?
  var commandPathProvider: () async -> String?
  var commandLookupOutcomeProvider: (() async -> CommandLookupOutcome)?
  var fileIsExecutable: (String) -> Bool
  var homeDirectory: URL
  var includeFallbacks: Bool

  init(
    configuredPath: String? = nil,
    commandPathProvider: (() async -> String?)? = nil,
    commandLookupOutcomeProvider: (() async -> CommandLookupOutcome)? = nil,
    fileIsExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    includeFallbacks: Bool = true
  ) {
    self.configuredPath = configuredPath
    if let commandLookupOutcomeProvider {
      self.commandLookupOutcomeProvider = commandLookupOutcomeProvider
      self.commandPathProvider = {
        if case let .found(path) = await commandLookupOutcomeProvider() { return path }
        return nil
      }
    } else if let commandPathProvider {
      self.commandLookupOutcomeProvider = nil
      self.commandPathProvider = commandPathProvider
    } else {
      self.commandLookupOutcomeProvider = { await CodexExecutableResolver.commandPathOutcome("agy") }
      self.commandPathProvider = { await CodexExecutableResolver.commandPath("agy") }
    }
    self.fileIsExecutable = fileIsExecutable
    self.homeDirectory = homeDirectory
    self.includeFallbacks = includeFallbacks
  }

  func resolve() async -> AntigravityExecutable? {
    await resolveDetailed().executable
  }

  func resolveDetailed() async -> (executable: AntigravityExecutable?, inconclusive: Bool) {
    if let configuredPath = configuredPath?.expandingTilde(with: homeDirectory.path),
       fileIsExecutable(configuredPath) {
      return (AntigravityExecutable(path: configuredPath, source: "Configured"), false)
    }

    guard includeFallbacks else {
      return (nil, false)
    }

    let candidates: [(String, String)] = [
      (homeDirectory.appendingPathComponent(".local/bin/agy").path, "~/.local/bin"),
      ("/opt/homebrew/bin/agy", "/opt/homebrew/bin"),
      ("/usr/local/bin/agy", "/usr/local/bin")
    ]

    for (path, source) in candidates where fileIsExecutable(path) {
      return (AntigravityExecutable(path: path, source: source), false)
    }

    if let commandLookupOutcomeProvider {
      switch await commandLookupOutcomeProvider() {
      case let .found(commandPath) where fileIsExecutable(commandPath):
        return (AntigravityExecutable(path: commandPath, source: "PATH"), false)
      case .inconclusive:
        return (nil, true)
      case .found, .notFound:
        return (nil, false)
      }
    }

    if let commandPath = await commandPathProvider(),
       fileIsExecutable(commandPath) {
      return (AntigravityExecutable(path: commandPath, source: "PATH"), false)
    }

    return (nil, false)
  }
}

private extension String {
  func expandingTilde(with homePath: String) -> String {
    guard hasPrefix("~/") else {
      return self
    }
    return homePath + dropFirst(1)
  }
}
