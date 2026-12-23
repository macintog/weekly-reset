import ServiceManagement
import SwiftUI

struct NotificationSettingsLink: View {
  var compact = false

  var body: some View {
    Button {
      if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
        NSWorkspace.shared.open(url)
      }
    } label: {
      Label(compact ? "Off · Open Settings" : "Notifications off · Open Settings", systemImage: "bell.slash")
    }
    .accessibilityIdentifier("notificationStateValue")
  }
}

struct PreferencesView: View {
  @ObservedObject var monitor: LimitMonitor
  @ObservedObject var updater: AppUpdater
  let done: () -> Void

  @State private var loginStatus: SMAppService.Status = .notRegistered
  @State private var loginPending = false
  @State private var loginError = false
  @State private var testStatus = ""

  private var bothSourcesEnabled: Bool {
    monitor.preferences.codexEnabled && monitor.preferences.antigravityEnabled
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Text("Settings").font(.title2.bold())
        Spacer()
        Button("Done", action: done).keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("settingsDone")
      }

      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 16) {
          Text("Sources").foregroundStyle(.secondary)
          Spacer(minLength: 4)
          Toggle("Antigravity", isOn: Binding(
            get: { monitor.preferences.antigravityEnabled },
            set: { monitor.setSourceEnabled(.antigravity, enabled: $0) }
          ))
          .disabled(monitor.preferences.antigravityEnabled && !monitor.preferences.codexEnabled)
          .accessibilityIdentifier("sourceToggleAntigravity")

          Toggle("Codex", isOn: Binding(
            get: { monitor.preferences.codexEnabled },
            set: { monitor.setSourceEnabled(.codex, enabled: $0) }
          ))
          .disabled(monitor.preferences.codexEnabled && !monitor.preferences.antigravityEnabled)
          .accessibilityIdentifier("sourceToggleCodex")
        }

        if bothSourcesEnabled {
          Picker("Order", selection: $monitor.preferences.sourceOrder) {
            ForEach(QuotaSourceOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("sourceOrderPicker")
        }
      }

      Picker("Menu bar", selection: $monitor.preferences.display) {
        ForEach(MenuDisplay.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("menuDisplay")

      Toggle("Launch at login", isOn: Binding(
        get: { loginStatus == .enabled || loginStatus == .requiresApproval },
        set: changeLogin
      )).disabled(loginPending || monitor.isFixture)
        .accessibilityIdentifier("launchAtLogin")
      if loginStatus == .requiresApproval || loginError {
        Button(loginError ? "Check Login Items in Settings" : "Approve in Login Items") {
          SMAppService.openSystemSettingsLoginItems()
        }
      }
      Divider()
      HStack {
        Text("Notifications").font(.headline)
        Spacer()
        if monitor.notificationState == .denied {
          NotificationSettingsLink(compact: true).controlSize(.small)
        } else {
          Text(monitor.notificationState.displayName).foregroundStyle(.secondary)
            .accessibilityIdentifier("notificationStateValue")
        }
      }
      VStack(alignment: .leading, spacing: 9) {
        threshold("Low at", enabled: $monitor.preferences.alertLow,
                  value: $monitor.preferences.low, range: (monitor.preferences.critical + 1)...99)
        threshold("Critical below", enabled: $monitor.preferences.alertCritical,
                  value: $monitor.preferences.critical, range: 1...(monitor.preferences.low - 1))
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
          GridRow {
            Toggle("Weekly limit reached", isOn: $monitor.preferences.exhausted)
            Toggle("Weekly quota restored", isOn: $monitor.preferences.restored)
          }
          GridRow {
            if monitor.preferences.codexEnabled {
              Toggle("New reset", isOn: $monitor.preferences.grants)
            } else {
              Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            Toggle("Play sound", isOn: $monitor.preferences.sound)
          }
        }
        if monitor.preferences.codexEnabled {
          HStack {
            Text("Before expiry").foregroundStyle(.secondary)
            Spacer()
            Toggle("1 day", isOn: $monitor.preferences.oneDay)
            Toggle("1 hour", isOn: $monitor.preferences.oneHour)
          }
        }
        HStack {
          Button("Send test notification") {
            Task {
              do {
                try await monitor.sendTest()
                testStatus = "Sent"
              } catch {
                testStatus = "Couldn’t send"
                await monitor.checkPermissions()
              }
            }
          }.disabled(!monitor.notificationState.allowsDelivery || monitor.isFixture)
            .accessibilityIdentifier("testNotification")
          Text(testStatus).foregroundStyle(.secondary)
        }
      }
      Divider()
      HStack {
        Text(monitor.buildIdentity.displayText).accessibilityIdentifier("buildIdentityValue")
        Spacer()
        Button(updater.availableUpdate ?? "Check for Updates", action: updater.checkForUpdates)
          .disabled(!updater.canCheckForUpdates || monitor.isFixture)
          .accessibilityIdentifier("checkForUpdatesButton")
        Link(destination: URL(string: "https://github.com/macintog/weekly-reset")!) {
          Image(systemName: "info.circle")
        }.accessibilityLabel("Open GitHub project page").accessibilityIdentifier("projectInfoButton")
      }
      HStack {
        Text(DisplayFormatters.sourceLabel(monitor.sourcePath))
          .lineLimit(1).truncationMode(.middle).help(monitor.sourcePath)
          .accessibilityIdentifier("sourcePathValue")
        Spacer()
        if let date = monitor.lastSuccess {
          Text("Checked \(date, style: .time)").fixedSize()
            .accessibilityIdentifier("lastCheckValue")
        }
      }.font(.caption).foregroundStyle(.secondary)
    }
    .onAppear { readLogin() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      readLogin()
    }
  }

  private func threshold(_ text: String, enabled: Binding<Bool>,
                         value: Binding<Int>, range: ClosedRange<Int>) -> some View {
    HStack {
      Toggle(text, isOn: enabled)
      Spacer()
      Stepper("\(value.wrappedValue)%", value: value, in: range)
        .monospacedDigit().disabled(!enabled.wrappedValue)
        .accessibilityLabel(text)
    }
  }

  private func readLogin() {
    if !monitor.isFixture { loginStatus = SMAppService.mainApp.status }
  }

  private func changeLogin(_ enabled: Bool) {
    guard !monitor.isFixture, !loginPending else { return }
    loginPending = true
    loginError = false
    Task {
      defer {
        readLogin()
        loginPending = false
      }
      do {
        if enabled { try SMAppService.mainApp.register() }
        else { try await SMAppService.mainApp.unregister() }
      } catch {
        loginError = true
      }
    }
  }
}
