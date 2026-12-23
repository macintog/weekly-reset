import AppKit
import Foundation
import Darwin

enum CommandLookupOutcome: Equatable, Sendable {
  case found(String)
  case notFound
  case inconclusive
}

struct CodexExecutable: Equatable {
  let path: String
  let source: String
}

struct CodexExecutableResolver {
  var configuredPath: String?
  var commandPathProvider: () async -> String?
  var commandLookupOutcomeProvider: (() async -> CommandLookupOutcome)?
  var fileIsExecutable: (String) -> Bool
  var homeDirectory: URL
  var launchServicesAppURLProvider: (String) -> URL?
  var runningApplicationURLsProvider: () -> [URL]
  var includeFallbacks: Bool

  init(
    configuredPath: String? = nil,
    commandPathProvider: (() async -> String?)? = nil,
    commandLookupOutcomeProvider: (() async -> CommandLookupOutcome)? = nil,
    fileIsExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    includeFallbacks: Bool = true,
    launchServicesAppURLProvider: @escaping (String) -> URL? = {
      NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
    },
    runningApplicationURLsProvider: @escaping () -> [URL] = {
      NSWorkspace.shared.runningApplications.compactMap { application in
        let supportedNames = ["ChatGPT", "Codex"]
        guard supportedNames.contains(application.localizedName ?? "")
          || supportedNames.map({ "\($0).app" }).contains(application.bundleURL?.lastPathComponent ?? "")
        else { return nil }
        return application.bundleURL
      }
    }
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
      self.commandLookupOutcomeProvider = { await Self.commandPathOutcome("codex") }
      self.commandPathProvider = { await Self.commandPath("codex") }
    }
    self.fileIsExecutable = fileIsExecutable
    self.homeDirectory = homeDirectory
    self.includeFallbacks = includeFallbacks
    self.launchServicesAppURLProvider = launchServicesAppURLProvider
    self.runningApplicationURLsProvider = runningApplicationURLsProvider
  }

  func resolve() async -> CodexExecutable? {
    await resolveDetailed().executable
  }

  func resolveDetailed() async -> (executable: CodexExecutable?, inconclusive: Bool) {
    if let configuredPath = configuredPath?.expandingTilde(with: homeDirectory.path),
       fileIsExecutable(configuredPath) {
      return (CodexExecutable(path: configuredPath, source: "Configured"), false)
    }

    guard includeFallbacks else {
      return (nil, false)
    }

    for appURL in [
      URL(fileURLWithPath: "/Applications/ChatGPT.app"),
      URL(fileURLWithPath: "/Applications/Codex.app")
    ] {
      if let path = bundledExecutable(in: appURL) {
        return (CodexExecutable(path: path, source: "/Applications"), false)
      }
    }

    for appName in ["ChatGPT.app", "Codex.app"] {
      let appURL = homeDirectory
        .appendingPathComponent("Applications", isDirectory: true)
        .appendingPathComponent(appName, isDirectory: true)
      if let path = bundledExecutable(in: appURL) {
        return (CodexExecutable(path: path, source: "~/Applications"), false)
      }
    }

    // The installed ChatGPT app currently registers this bundle identifier.
    // Launch Services resolves it even when the user moves the app outside the
    // conventional Applications folders.
    if let appURL = launchServicesAppURLProvider("com.openai.codex"),
       let path = bundledExecutable(in: appURL) {
      return (CodexExecutable(path: path, source: "LaunchServices"), false)
    }

    // A running supported app supplies its exact bundle URL even if it is not
    // registered or lives outside a conventional Applications folder.
    for appURL in runningApplicationURLsProvider() {
      if let path = bundledExecutable(in: appURL) {
        return (CodexExecutable(path: path, source: "LaunchServices"), false)
      }
    }

    // Prefer the CLI inside the installed app over a PATH shim. App bundle
    // layouts can move during an update while an older shim remains executable
    // but points at the removed location.
    if let commandLookupOutcomeProvider {
      switch await commandLookupOutcomeProvider() {
      case let .found(commandPath) where fileIsExecutable(commandPath):
        return (CodexExecutable(path: commandPath, source: "PATH"), false)
      case .inconclusive:
        return (nil, true)
      case .found, .notFound:
        return (nil, false)
      }
    }

    if let commandPath = await commandPathProvider(),
       fileIsExecutable(commandPath) {
      return (CodexExecutable(path: commandPath, source: "PATH"), false)
    }

    return (nil, false)
  }

  private func bundledExecutable(in appURL: URL) -> String? {
    for relativePath in [
      "Contents/Resources/codex-cli/bin/codex",
      "Contents/Resources/codex"
    ] {
      let path = appURL.appendingPathComponent(relativePath).path
      if fileIsExecutable(path) {
        return path
      }
    }
    return nil
  }

  static func commandPath(_ command: String) async -> String? {
    if case let .found(path) = await commandPathOutcome(command) {
      return path
    }
    return nil
  }

  static func commandPathOutcome(_ command: String) async -> CommandLookupOutcome {
    await commandOutputOutcome(
      executableURL: URL(fileURLWithPath: "/usr/bin/env"),
      arguments: ["bash", "-lc", "command -v \(command)"],
      timeout: 2
    )
  }

  static func commandOutput(
    executableURL: URL,
    arguments: [String],
    timeout: TimeInterval
  ) async -> String? {
    if case let .found(output) = await commandOutputOutcome(
      executableURL: executableURL,
      arguments: arguments,
      timeout: timeout
    ) {
      return output
    }
    return nil
  }

  // Login profiles can block or write to either pipe. Keep discovery off the
  // main actor and drain both streams while enforcing one wall-clock deadline.
  static func commandOutputOutcome(
    executableURL: URL,
    arguments: [String],
    timeout: TimeInterval
  ) async -> CommandLookupOutcome {
    await Task.detached(priority: .utility) {
      let process = Process()
      let output = Pipe()
      let errors = Pipe()
      process.executableURL = executableURL
      process.arguments = arguments
      process.standardOutput = output
      process.standardError = errors
      process.standardInput = FileHandle.nullDevice

      let handles = [output.fileHandleForReading, errors.fileHandleForReading]
      defer { handles.forEach { $0.closeFile() } }
      for handle in handles {
        let descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
          return .inconclusive
        }
      }
      do {
        try process.run()
      } catch {
        return .inconclusive
      }

      let boundedTimeout = timeout.isFinite ? min(30, max(0.05, timeout)) : 2
      let deadline = ProcessInfo.processInfo.systemUptime + boundedTimeout
      var data = Data()
      var outputTooLarge = false
      var openStreams = [true, true]
      var buffer = [UInt8](repeating: 0, count: 16_384)

      func drain() {
        // Bound each pass so a continuously noisy child cannot starve timeout
        // checks or the other stream. Discard stderr and cap captured stdout.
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
              if data.count + count <= 65_536 {
                data.append(contentsOf: buffer.prefix(count))
              } else {
                outputTooLarge = true
              }
            }
          }
        }
      }

      while true {
        drain()
        if !process.isRunning {
          drain()
          if outputTooLarge { return .inconclusive }
          guard process.terminationStatus == 0 else { return .notFound }
          guard let value = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty else {
            return .notFound
          }
          return .found(value)
        }
        if ProcessInfo.processInfo.systemUptime >= deadline {
          // Only this discovery process belongs to us; never signal a shell's
          // process group, which may contain independently launched work.
          kill(process.processIdentifier, SIGKILL)
          process.waitUntilExit()
          return .inconclusive
        }
        var descriptors = handles.enumerated().compactMap { index, handle in
          openStreams[index]
            ? pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            : nil
        }
        _ = poll(&descriptors, nfds_t(descriptors.count), 25)
      }
    }.value
  }

}

private extension String {
  var nonEmpty: String? {
    isEmpty ? nil : self
  }

  func expandingTilde(with homePath: String) -> String {
    guard hasPrefix("~/") else {
      return self
    }
    return homePath + dropFirst(1)
  }
}
