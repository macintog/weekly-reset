import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  private var wakeObserver: NSObjectProtocol?
  private var screenSleepObserver: NSObjectProtocol?
  private var screenWakeObserver: NSObjectProtocol?
  private var screenLockObserver: NSObjectProtocol?
  private var screenUnlockObserver: NSObjectProtocol?
  private var tooltipUpdates: AnyCancellable?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    AppServices.monitor.start()
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in await AppServices.monitor.didWake() }
    }
    screenSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in AppServices.monitor.setScreenAsleep(true) }
    }
    screenWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
    ) { _ in
      Task { @MainActor in AppServices.monitor.setScreenAsleep(false) }
    }
    screenLockObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
    ) { _ in
      Task { @MainActor in AppServices.monitor.setScreenLocked(true) }
    }
    screenUnlockObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
    ) { _ in
      Task { @MainActor in AppServices.monitor.setScreenLocked(false) }
    }
    PopoverDiagnostics.record("launch")
    let clock = Timer.publish(every: 30, tolerance: 3, on: .main, in: .common).autoconnect().prepend(Date())
    tooltipUpdates = AppServices.monitor.$sourceEntries
      .combineLatest(AppServices.monitor.$preferences.map(\.display).removeDuplicates(), clock)
      .receive(on: DispatchQueue.main)
      .sink { entries, _, _ in
        PopoverAnchorController.shared.updateTooltip(MenuBarStatusLabel.tooltip(for: entries, now: Date()))
      }
  }
}

@MainActor
enum AppServices {
  static let monitor = LimitMonitor.live()
  static let updater = AppUpdater(startingUpdater: !monitor.isFixture)
}

@MainActor
@main
struct WeeklyResetApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @StateObject private var monitor: LimitMonitor
  @StateObject private var updater: AppUpdater

  init() {
    let monitor = AppServices.monitor
    let updater = AppServices.updater
    _monitor = StateObject(wrappedValue: monitor)
    _updater = StateObject(wrappedValue: updater)
  }

  var body: some Scene {
    MenuBarExtra {
      StatusPopoverView(monitor: monitor, updater: updater)
    } label: {
      MenuBarStatusLabel(
        entries: monitor.sourceEntries,
        isRefreshing: monitor.isRefreshing,
        display: monitor.preferences.display
      )
    }
    .menuBarExtraStyle(.window)
  }
}
