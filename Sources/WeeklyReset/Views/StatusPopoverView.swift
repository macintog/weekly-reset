import AppKit
import SwiftUI

struct StatusPopoverView: View {
  @ObservedObject var monitor: LimitMonitor
  @ObservedObject var updater: AppUpdater
  @State private var settings = false
  @State private var selectedDetailSource: QuotaSourceID?

  init(
    monitor: LimitMonitor,
    updater: AppUpdater,
    initialDetailSource: QuotaSourceID? = nil
  ) {
    self.monitor = monitor
    self.updater = updater
    _selectedDetailSource = State(initialValue: initialDetailSource)
  }

  private var isMultiSource: Bool {
    monitor.sourceEntries.count >= 2
  }

  private var isInDetailView: Bool {
    isMultiSource && selectedDetailSource != nil
  }

  var body: some View {
    Group {
      if settings {
        PreferencesView(monitor: monitor, updater: updater) { settings = false }
          .padding(18)
      } else {
        VStack(spacing: 0) {
          VStack(spacing: 16) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
              mainContent(now: context.date)
            }
            if monitor.shouldShowAntigravityPrompt {
              AntigravityDetectedBanner(
                onAdd: monitor.enableAntigravityFromPrompt,
                onDismiss: monitor.dismissAntigravityPrompt
              )
            }
            if monitor.notificationState == .denied { NotificationSettingsLink() }
          }
          .padding(.top, 18)
          .padding(.horizontal, 18)
          .padding(.bottom, 16)
          .background {
            if isInDetailView {
              DetailBackClickSurface {
                selectedDetailSource = nil
              }
            }
          }

          Divider()
            .padding(.horizontal, 18)

          HStack(spacing: 12) {
            Button(action: monitor.refreshNow) {
              Label(monitor.isRefreshing ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(monitor.isRefreshing)
            .accessibilityIdentifier("refreshButton")
            .keyboardShortcut("r")
            Spacer()
            Button { settings = true } label: {
              Image(systemName: "gearshape")
                .font(.system(size: 16))
                .overlay(alignment: .topTrailing) {
                  if updater.availableUpdate != nil {
                    Circle().fill(.blue).frame(width: 7, height: 7)
                  }
                }
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(updater.availableUpdate ?? "Settings")
            .accessibilityIdentifier("settingsButton")
            .accessibilityLabel("Settings")
            .keyboardShortcut(",")
            Button("Quit", action: monitor.quit)
              .accessibilityIdentifier("quitButton")
              .keyboardShortcut("q")
          }
          .padding(.top, 16)
          .padding(.horizontal, 18)
          .padding(.bottom, 18)
        }
      }
    }
    .frame(width: 386)
    .modifier(PopoverContentMeasurement())
    .frame(maxHeight: .infinity, alignment: .top)
    .transaction { $0.animation = nil }
    .task {
      await monitor.checkPermissions()
      monitor.refreshIfStaleOnPopoverOpen()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
      guard let window = notification.object as? NSWindow,
            window.level != .statusBar,
            window.frame.width <= 420 else {
        return
      }
      Task { await monitor.checkPermissions() }
      monitor.refreshIfStaleOnPopoverOpen()
    }
    .onChange(of: monitor.sourceEntries.map(\.id)) { _, activeIDs in
      if let selected = selectedDetailSource, !activeIDs.contains(selected) || activeIDs.count < 2 {
        selectedDetailSource = nil
      }
    }
  }

  @ViewBuilder
  private func mainContent(now: Date) -> some View {
    if isMultiSource {
      if let detailID = selectedDetailSource,
         let entry = monitor.sourceEntries.first(where: { $0.id == detailID }) {
        VStack(spacing: 14) {
          Button {
            selectedDetailSource = nil
          } label: {
            HStack {
              Label("All quotas", systemImage: "chevron.left")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
              Spacer()
              Text(entry.displayName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .accessibilityIdentifier("detailSourceTitle")
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .keyboardShortcut(.escape, modifiers: [])
          .accessibilityIdentifier("detailBackButton")
          Divider()
            .allowsHitTesting(false)
          singleOverview(for: entry, now: now, inDetailView: true)
        }
      } else {
        MultiSourceOverviewView(
          entries: monitor.sourceEntries,
          now: now,
          preferences: monitor.preferences,
          onSelect: { selectedDetailSource = $0 },
          onRetry: { monitor.retrySource($0) }
        )
      }
    } else if let only = monitor.sourceEntries.first {
      singleOverview(for: only, now: now)
    } else {
      overview(now: now)
    }
  }

  @ViewBuilder
  private func singleOverview(for entry: QuotaSourceEntry, now: Date, inDetailView: Bool = false) -> some View {
    switch entry.state {
    case .idle, .loading:
      HStack(spacing: 12) {
        ProgressView().controlSize(.small)
        Text("Checking weekly capacity…").foregroundStyle(.secondary)
      }
      .frame(height: 84)
      .allowsHitTesting(!inDetailView)
    case let .ready(snapshot):
      WeeklyOverviewView(
        snapshot: snapshot,
        now: now,
        preferences: monitor.preferences,
        passThroughClicks: inDetailView
      )
    case let .signedOut(message, _):
      UnavailableView(
        message: message,
        lastSuccess: entry.lastSuccess,
        sourceName: entry.displayName,
        isSignedOut: true,
        passThroughClicks: inDetailView,
        onRetry: { monitor.retrySource(entry.id) }
      )
    case let .failed(message, _):
      UnavailableView(
        message: message,
        lastSuccess: entry.lastSuccess,
        sourceName: entry.displayName,
        isSignedOut: false,
        passThroughClicks: inDetailView,
        onRetry: { monitor.retrySource(entry.id) }
      )
    }
  }

  @ViewBuilder
  private func overview(now: Date) -> some View {
    switch monitor.state {
    case .idle, .loading:
      HStack(spacing: 12) {
        ProgressView().controlSize(.small)
        Text("Checking weekly capacity…").foregroundStyle(.secondary)
      }.frame(height: 84)
    case .ready(let snapshot):
      WeeklyOverviewView(snapshot: snapshot, now: now, preferences: monitor.preferences)
    case .failed(let message):
      UnavailableView(message: message, lastSuccess: monitor.lastSuccess)
    }
  }
}

private struct DetailBackClickSurface: NSViewRepresentable {
  let onClick: () -> Void

  func makeNSView(context: Context) -> ClickView {
    ClickView(onClick: onClick)
  }

  func updateNSView(_ view: ClickView, context: Context) {
    view.onClick = onClick
  }

  final class ClickView: NSView {
    var onClick: () -> Void

    init(onClick: @escaping () -> Void) {
      self.onClick = onClick
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
      true
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if bounds.contains(point) {
        onClick()
      }
    }
  }
}

private struct AntigravityDetectedBanner: View {
  let onAdd: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Text("Antigravity detected")
        .font(.body.weight(.medium))
      Spacer(minLength: 4)
      Button("Add", action: onAdd)
        .controlSize(.small)
        .accessibilityIdentifier("addAntigravityPromptButton")
      Button("Dismiss", action: onDismiss)
        .buttonStyle(.plain)
        .font(.body)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("dismissAntigravityPromptButton")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("antigravityDetectedBanner")
  }
}

struct MultiSourceOverviewView: View {
  let entries: [QuotaSourceEntry]
  let now: Date
  let preferences: Preferences
  let onSelect: (QuotaSourceID) -> Void
  let onRetry: (QuotaSourceID) -> Void

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
        if index > 0 {
          Divider().padding(.vertical, 10)
        }
        QuotaSourceRowView(
          entry: entry,
          shortcutIndex: index + 1,
          now: now,
          preferences: preferences,
          onSelect: { onSelect(entry.id) },
          onRetry: { onRetry(entry.id) }
        )
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("multiSourceOverview")
  }
}

private struct QuotaSourceRowView: View {
  let entry: QuotaSourceEntry
  let shortcutIndex: Int
  let now: Date
  let preferences: Preferences
  let onSelect: () -> Void
  let onRetry: () -> Void

  @State private var hovered = false
  @State private var copiedLoginCommand = false
  @Environment(\.colorScheme) private var colorScheme

  private var warningText: Color {
    colorScheme == .dark ? .orange : Color(red: 0.61, green: 0.28, blue: 0.02)
  }

  private var healthyText: Color {
    colorScheme == .dark ? .green : Color(red: 0.02, green: 0.43, blue: 0.25)
  }

  private var alarmText: Color {
    Color(nsColor: .systemRed)
  }

  private var creditsAccent: Color {
    Color(nsColor: .systemBlue)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button(action: onSelect) {
        VStack(alignment: .leading, spacing: 8) {
          headerRow
          gaugeRow
          statusRow
          if entry.id == .codex, let snapshot = entry.state.displaySnapshot {
            codexExtrasRow(for: snapshot)
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
          hovered ? Color.primary.opacity(0.055) : Color.clear,
          in: RoundedRectangle(cornerRadius: 10)
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovered = $0 }
      .keyboardShortcut(KeyEquivalent(Character("\(shortcutIndex)")), modifiers: .command)
      .accessibilityIdentifier("sourceRow_\(entry.id.rawValue)")

      if entry.state.isUnavailable {
        recoveryRow
          .padding(.horizontal, 8)
      }
    }
  }

  private var headerRow: some View {
    HStack(spacing: 8) {
      Text(entry.displayName)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(entry.state.isUnavailable ? .secondary : .primary)
      Spacer(minLength: 4)
      if let snapshot = entry.state.displaySnapshot {
        Text(DisplayFormatters.percentage(snapshot.remainingPercent))
          .font(.system(size: 17, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundStyle(percentColor(for: snapshot))
          .opacity(entry.state.isUnavailable ? 0.55 : 1)
          .accessibilityIdentifier("sourceRemaining_\(entry.id.rawValue)")
      } else if entry.state.isUnavailable {
        Text("—")
          .font(.system(size: 17, weight: .bold, design: .rounded))
          .foregroundStyle(.secondary)
          .accessibilityIdentifier("sourceRemaining_\(entry.id.rawValue)")
      } else {
        ProgressView().controlSize(.mini)
      }
      Image(systemName: "chevron.right")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
  }

  private var gaugeRow: some View {
    let snapshot = entry.state.displaySnapshot
    let pace = snapshot.flatMap { WeeklyPace(snapshot: $0, now: now) }
    let band: QuotaIndicatorBand = {
      guard let snapshot else { return .unknown }
      return MenuBarMultiLimitPresentation.rowBand(
        remainingPercent: snapshot.remainingPercent,
        isShortWindowBlocking: entry.isShortWindowBlocking
      )
    }()

    return HStack(spacing: 10) {
      PaceProgressBarView(
        percent: snapshot?.remainingPercent,
        paceMarkPercent: pace?.timeRemaining,
        band: band,
        dimmed: entry.state.isUnavailable
      )
      .frame(height: 14)

      Text(countdownText(for: snapshot))
        .font(.headline)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(minWidth: 48, alignment: .trailing)
        .accessibilityIdentifier("sourceCountdown_\(entry.id.rawValue)")
    }
  }

  @ViewBuilder
  private var statusRow: some View {
    if let snapshot = entry.state.snapshot {
      let usageSource = UsageSourcePresentation.derive(from: snapshot)
      let pace = WeeklyPace(snapshot: snapshot, now: now)
      HStack(spacing: 6) {
        if let usageSource {
          Text(usageSource.status)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(usageSource.style == .creditsActive ? creditsAccent : warningText)
            .lineLimit(1)
        } else if let pace {
          let warning = pace.isRunningLow || pace.capacity <= 0
          Text(pace.summary)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(warning ? warningText : healthyText)
            .lineLimit(1)
        } else if snapshot.resetsAt <= now {
          Text("Awaiting updated quota")
            .font(.body)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Spacer(minLength: 4)

        if let short = snapshot.shortWindow {
          shortInlineText(short)
        }
      }
    } else if entry.state.isUnavailable {
      HStack(spacing: 6) {
        Text(entry.state.isSignedOut ? "Sign in required" : "Unavailable")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(warningText)
        Spacer(minLength: 4)
        if let last = entry.lastSuccess {
          Text("Checked \(last, style: .time)")
            .font(.body)
            .foregroundStyle(.secondary)
        }
      }
    } else {
      Text("Checking weekly capacity…")
        .font(.body)
        .foregroundStyle(.secondary)
    }
  }

  private func shortInlineText(_ short: ShortLimitSnapshot) -> some View {
    let countdown = short.resetsAt.flatMap { DisplayFormatters.countdown(until: $0, now: now) }
    let text: String
    if short.isExhausted {
      text = countdown.map { "5h exhausted · \($0)" } ?? "5h exhausted"
    } else {
      let pct = DisplayFormatters.percentage(short.remainingPercent)
      text = countdown.map { "5h \(pct) · \($0)" } ?? "5h \(pct)"
    }
    return Text(text)
      .font(.body)
      .monospacedDigit()
      .foregroundStyle(short.isExhausted ? warningText : .secondary)
      .lineLimit(1)
      .minimumScaleFactor(0.92)
      .accessibilityIdentifier("sourceShort_\(entry.id.rawValue)")
  }

  @ViewBuilder
  private func codexExtrasRow(for snapshot: RateLimitSnapshot) -> some View {
    let creditsState = UsageCreditsState(credits: snapshot.credits)
    let isCreditsActive = UsageSourcePresentation.derive(from: snapshot)?.isCreditsActive == true
    let banked = snapshot.resetCredits.map { ResetCreditPresentation(resetCredits: $0, now: now, preferences: preferences) }

    if creditsState.shouldDisplayRow || banked != nil {
      HStack(spacing: 6) {
        if creditsState.shouldDisplayRow {
          let label = isCreditsActive
            ? "Credits \(DisplayFormatters.creditBalanceValue(creditsState)) · Active"
            : "Credits \(DisplayFormatters.creditBalanceValue(creditsState))"
          Text(label)
            .foregroundStyle(isCreditsActive ? creditsAccent : .secondary)
        }
        if creditsState.shouldDisplayRow && banked != nil {
          Text("·").foregroundStyle(.tertiary)
        }
        if let banked {
          let count = snapshot.resetCredits?.availableCount ?? 0
          let noun = count == 1 ? "banked reset" : "banked resets"
          let tint: Color = {
            if banked.expiryAlert?.level == .critical { return alarmText }
            if banked.expiryAlert != nil { return warningText }
            return .purple
          }()
          Text("\(count) \(noun)")
            .foregroundStyle(tint)
        }
      }
      .font(.body.weight(.medium))
      .monospacedDigit()
      .lineLimit(1)
      .minimumScaleFactor(0.9)
      .accessibilityIdentifier("codexCompactExtras")
    }
  }

  private var recoveryRow: some View {
    HStack(spacing: 8) {
      if entry.state.isSignedOut && entry.id == .antigravity {
        Text("Run agy login")
          .font(.body)
          .foregroundStyle(.secondary)
        Button(copiedLoginCommand ? "Copied" : "Copy") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("agy login", forType: .string)
          copiedLoginCommand = true
        }
        .controlSize(.small)
      }
      Spacer(minLength: 4)
      Button("Retry", action: onRetry)
        .controlSize(.small)
        .accessibilityIdentifier("retrySource_\(entry.id.rawValue)")
    }
  }

  private func percentColor(for snapshot: RateLimitSnapshot) -> Color {
    if entry.state.isUnavailable { return .secondary }
    switch MenuBarMultiLimitPresentation.rowBand(
      remainingPercent: snapshot.remainingPercent,
      isShortWindowBlocking: entry.isShortWindowBlocking
    ) {
    case .alarm: return alarmText
    case .caution: return warningText
    case .healthy, .unknown, .failed: return .primary
    }
  }

  private func countdownText(for snapshot: RateLimitSnapshot?) -> String {
    guard let snapshot else { return "—" }
    return DisplayFormatters.countdown(until: snapshot.resetsAt, now: now) ?? "—"
  }
}

struct PaceProgressBarView: View {
  let percent: Double?
  let paceMarkPercent: Double?
  let band: QuotaIndicatorBand
  var dimmed: Bool = false

  private var fillColor: Color {
    guard percent != nil else { return .secondary }
    switch band {
    case .healthy: return .green
    case .caution: return .orange
    case .alarm: return .red
    case .unknown, .failed: return .secondary
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let width = max(1, proxy.size.width)
      let barHeight: CGFloat = 7
      let fraction = min(1, max(0, (percent ?? 0) / 100))
      let fillWidth = fraction > 0 ? max(barHeight, width * fraction) : 0

      ZStack(alignment: .leading) {
        Capsule()
          .fill(.quaternary)
          .frame(height: barHeight)

        if fillWidth > 0 {
          Capsule()
            .fill(fillColor.gradient)
            .opacity(dimmed ? 0.35 : 1)
            .frame(width: min(width, fillWidth), height: barHeight)
        }

        if let paceMarkPercent, paceMarkPercent > 0.5, paceMarkPercent < 99.5 {
          let tickX = min(width - 2, max(2, width * (paceMarkPercent / 100)))
          Capsule()
            .fill(Color.primary.opacity(dimmed ? 0.35 : 0.78))
            .overlay(
              Capsule()
                .stroke(Color(nsColor: .windowBackgroundColor).opacity(0.75), lineWidth: 0.75)
            )
            .frame(width: 2.2, height: 13)
            .position(x: tickX, y: proxy.size.height / 2)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .accessibilityHidden(true)
  }
}

struct UnavailableView: View {
  let message: String
  let lastSuccess: Date?
  var sourceName: String = "Codex"
  var isSignedOut: Bool = false
  var passThroughClicks: Bool = false
  var onRetry: (() -> Void)? = nil
  @State private var details = false
  @State private var copiedLogin = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 14) {
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.largeTitle).foregroundStyle(.orange)
          .allowsHitTesting(!passThroughClicks)
        VStack(alignment: .leading, spacing: 4) {
          Text(isSignedOut ? "\(sourceName) sign-in required" : "Weekly limit unavailable")
            .font(.title3.bold())
            .allowsHitTesting(!passThroughClicks)
          if isSignedOut && sourceName == "Antigravity" {
            HStack(spacing: 8) {
              Text("Run agy login and refresh.")
                .foregroundStyle(.secondary)
                .allowsHitTesting(!passThroughClicks)
              Button(copiedLogin ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("agy login", forType: .string)
                copiedLogin = true
              }
              .controlSize(.small)
            }
          } else if let lastSuccess {
            Text("Last checked \(DisplayFormatters.reset.string(from: lastSuccess))")
              .accessibilityIdentifier("lastCheckValue")
              .allowsHitTesting(!passThroughClicks)
          } else {
            Text("Check your \(sourceName) connection and refresh.")
              .allowsHitTesting(!passThroughClicks)
          }
        }
      }
      DisclosureGroup("Error details", isExpanded: $details) {
        ScrollView {
          Text(message).font(.callout).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("lastErrorValue")
        }.frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
      }.foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct WeeklyOverviewView: View {
  let snapshot: RateLimitSnapshot
  let now: Date
  let preferences: Preferences
  var passThroughClicks: Bool = false
  @State private var expanded = false

  var body: some View {
    WeeklyOverviewContent(
      snapshot: snapshot,
      now: now,
      preferences: preferences,
      expanded: $expanded,
      passThroughClicks: passThroughClicks
    )
  }
}

struct WeeklyOverviewContent: View {
  let snapshot: RateLimitSnapshot
  let now: Date
  let preferences: Preferences
  @Binding var expanded: Bool
  var passThroughClicks: Bool = false
  @Environment(\.colorScheme) private var colorScheme

  private var warningText: Color {
    colorScheme == .dark ? .orange : Color(red: 0.61, green: 0.28, blue: 0.02)
  }

  private var healthyText: Color {
    colorScheme == .dark ? .green : Color(red: 0.02, green: 0.43, blue: 0.25)
  }

  private var creditsAccent: Color {
    Color(nsColor: .systemBlue)
  }

  private var usageSource: UsageSourcePresentation? {
    UsageSourcePresentation.derive(from: snapshot)
  }

  private var creditsState: UsageCreditsState {
    UsageCreditsState(credits: snapshot.credits)
  }

  private var weeklyPace: WeeklyPace? {
    WeeklyPace(snapshot: snapshot, now: now)
  }

  var body: some View {
    VStack(spacing: 16) {
      HStack(spacing: 22) {
        ZStack {
          LimitRingView(
            percent: snapshot.remainingPercent,
            size: 98,
            lineWidth: 10,
            paceMarkPercent: weeklyPace?.timeRemaining
          )
          .accessibilityHidden(true)
          Text(DisplayFormatters.percentage(snapshot.remainingPercent))
            .font(.system(size: 28, weight: .bold, design: .rounded))
            .monospacedDigit()
            .accessibilityIdentifier("weeklyRemainingValue")
            .accessibilityLabel("Weekly remaining")
            .accessibilityValue(DisplayFormatters.percentage(snapshot.remainingPercent))
        }
        VStack(alignment: .leading, spacing: 6) {
          Text("Weekly remaining").font(.system(size: 21, weight: .semibold, design: .rounded))
          heroSupportingStatus
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 6).padding(.vertical, 8)
      .allowsHitTesting(!passThroughClicks)

      Divider()
        .allowsHitTesting(!passThroughClicks)
      HStack(spacing: 12) {
        icon("calendar", color: .blue)
        VStack(alignment: .leading, spacing: 4) {
          Text(snapshot.resetsAt > now ? "Weekly reset" : "Scheduled reset").font(.headline)
          Text(DisplayFormatters.alertResetDayAndTime(snapshot.resetsAt, now: now))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("resetTimeValue")
        }
        Spacer(minLength: 0)
        if let duration = DisplayFormatters.countdown(until: snapshot.resetsAt, now: now) {
          Text(duration).monospacedDigit().font(.headline)
            .accessibilityIdentifier("resetCountdown")
        }
      }
      .allowsHitTesting(!passThroughClicks)
      if snapshot.shortWindow != nil || creditsState.shouldDisplayRow {
        Divider()
          .allowsHitTesting(!passThroughClicks)
        secondaryUsageDetails
          .allowsHitTesting(!passThroughClicks)
      }
      if let credits = snapshot.resetCredits {
        banked(credits)
      }
    }
  }

  // Reserve a consistent two-line height beside the ring so switching between
  // weekly pacing and active usage source never shifts the popover height.
  private var heroSupportingStatus: some View {
    ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 6) {
        Label("Using credits", systemImage: "checkmark.circle.fill")
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
        Text("58% of the week left")
          .lineLimit(1)
      }
      .opacity(0)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 6) {
        if let usageSource {
          Label {
            Text(usageSource.status)
              .foregroundStyle(usageSource.style == .creditsActive ? Color.primary : warningText)
          } icon: {
            Image(systemName: usageSource.symbolName)
              .foregroundStyle(usageSource.style == .creditsActive ? creditsAccent : warningText)
          }
          .font(.system(size: 14, weight: .semibold))
          .lineLimit(1)
          .minimumScaleFactor(0.9)
          .accessibilityIdentifier("usageSourceStatus")
          .accessibilityLabel("Usage source")
          .accessibilityValue(usageSource.status)

          Text(usageSource.detail)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .accessibilityIdentifier("usageSourceReason")
        } else if let pace = weeklyPace {
          let warning = pace.isRunningLow || pace.capacity <= 0
          Label(pace.summary, systemImage: warning ? "gauge.with.dots.needle.67percent" : "checkmark.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(warning ? warningText : healthyText)
            .lineLimit(1)
            .minimumScaleFactor(0.9)
            .accessibilityIdentifier("paceStatus")
            .help("Compares remaining capacity with the fraction of the week left. A gap over 5 percentage points warns of faster use.")
          Text("\(DisplayFormatters.percentage(pace.timeRemaining)) of the week left")
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if snapshot.resetsAt <= now {
          Text("Awaiting updated quota")
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
  }

  private var secondaryUsageDetails: some View {
    let isCreditsActive = usageSource?.isCreditsActive == true
    return VStack(alignment: .leading, spacing: 12) {
      if let short = snapshot.shortWindow {
        HStack(spacing: 12) {
          Image(systemName: "clock")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(short.isExhausted ? warningText : .secondary)
            .frame(width: 34, height: 34)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
              Text("5-hour limit")
                .font(.headline)
              Spacer(minLength: 4)
              Text("\(DisplayFormatters.percentage(short.remainingPercent)) left")
                .font(.headline)
                .monospacedDigit()
                .foregroundStyle(short.isExhausted ? warningText : .primary)
                .accessibilityIdentifier("fiveHourRemainingValue")
                .accessibilityLabel("5-hour limit remaining")
                .accessibilityValue(DisplayFormatters.percentage(short.remainingPercent))
            }
            HStack(spacing: 8) {
              let shortResetText = DisplayFormatters.shortWindowResetText(short.resetsAt, now: now)
              Text(shortResetText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("fiveHourResetTimeValue")
                .accessibilityLabel("5-hour limit reset")
                .accessibilityValue(shortResetText)
              Spacer(minLength: 4)
              if let resetDate = short.resetsAt,
                 let countdown = DisplayFormatters.countdown(until: resetDate, now: now) {
                Text(countdown)
                  .monospacedDigit()
                  .foregroundStyle(.secondary)
                  .accessibilityIdentifier("fiveHourResetCountdown")
              }
            }
          }
        }
      }

      if creditsState.shouldDisplayRow {
        HStack(spacing: 12) {
          Image(systemName: "creditcard")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isCreditsActive ? creditsAccent : .secondary)
            .frame(width: 34, height: 24)
            .accessibilityHidden(true)
          HStack(spacing: 6) {
            Text("Credits")
              .font(.headline)
              .foregroundStyle(isCreditsActive ? .primary : .secondary)
            if isCreditsActive {
              Text("· Active")
                .foregroundStyle(creditsAccent)
                .accessibilityHidden(true)
            }
          }
          Spacer(minLength: 4)
          Text(DisplayFormatters.creditBalanceValue(creditsState))
            .font(.headline)
            .monospacedDigit()
            .foregroundStyle(.primary)
            .accessibilityIdentifier("usageCreditBalanceValue")
            .accessibilityLabel("Credit balance")
            .accessibilityValue(DisplayFormatters.creditBalanceAccessible(creditsState))
        }
      }
    }
  }

  private func icon(_ name: String, color: Color) -> some View {
    Image(systemName: name).font(.system(size: 17, weight: .medium))
      .foregroundStyle(color).frame(width: 34, height: 34)
      .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
      .accessibilityHidden(true)
  }

  private func banked(_ credits: RateLimitResetCredits) -> some View {
    let presentation = ResetCreditPresentation(resetCredits: credits, now: now, preferences: preferences)
    return BankedResetCard(
      presentation: presentation,
      weeklyReset: snapshot.resetsAt,
      now: now,
      warningText: warningText,
      expanded: $expanded
    )
    .allowsHitTesting(!passThroughClicks || presentation.dates.count > 1)
  }
}

private struct BankedResetCard: View {
  let presentation: ResetCreditPresentation
  let weeklyReset: Date
  let now: Date
  let warningText: Color
  @Binding var expanded: Bool

  private var dates: [Date] { presentation.dates }
  private var before: Bool { dates.first.map { $0 < weeklyReset } ?? false }
  private var tint: Color {
    if presentation.expiryAlert?.level == .critical { return .red }
    return presentation.expiryAlert != nil ? .orange : .purple
  }

  private var deadlineText: Color {
    switch presentation.expiryAlert?.level {
    case .critical: Color(nsColor: .systemRed)
    case .warning: warningText
    case nil: .secondary
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if dates.count > 1 {
        Button { expanded.toggle() } label: {
          HStack {
            heading
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").foregroundStyle(.secondary)
              .rotationEffect(.degrees(expanded ? 180 : 0))
          }
          .frame(minHeight: 24)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bankedDetailsButton")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityHint(expanded ? "Hide other expirations" : "Show other expirations")
        details
      } else {
        heading
        if let expiry = presentation.firstText {
          Text("Expires " + expiry).foregroundStyle(.secondary)
            .accessibilityIdentifier("resetCreditExpiryValue")
        }
        if before { warning }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    .transaction { $0.animation = nil }
    .onChange(of: dates.count > 1) { _, available in
      if !available { expanded = false }
    }
  }

  private var heading: some View {
    Label {
      Text(presentation.countText).font(.headline)
        .accessibilityIdentifier("resetCreditCountValue")
    } icon: {
      Image(systemName: "ticket.fill").foregroundStyle(tint)
    }
  }

  private var warning: some View {
    Label("Expires before your weekly reset", systemImage: "clock.badge.exclamationmark")
      .font(.callout.weight(.medium))
      .foregroundStyle(deadlineText)
      .accessibilityIdentifier("expiryBeforeReset")
  }

  // Measure the summary and the two dates together. Toggling changes only
  // visibility, keeping the native host and its footer in place.
  private var details: some View {
    ZStack(alignment: .leading) {
      VStack(alignment: .leading, spacing: 6) {
        if let first = presentation.firstText {
          Text("First expires " + first).accessibilityIdentifier("resetCreditExpiryValue")
        }
        if before {
          warning
        } else if let first = dates.first,
                  let remaining = DisplayFormatters.countdown(until: first, now: now) {
          Label("Expires in " + remaining, systemImage: "clock").foregroundStyle(.secondary)
        }
      }
      .opacity(expanded ? 0 : 1)
      .accessibilityHidden(expanded)

      VStack(alignment: .leading, spacing: 6) {
        if let first = presentation.firstText { row(0, first) }
        if let second = presentation.secondText { row(1, second) }
      }
      .opacity(expanded && dates.count == 2 ? 1 : 0)
      .accessibilityHidden(!expanded || dates.count != 2)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .topLeading) {
      // An overlay gets the two-row viewport without affecting its size.
      if expanded && dates.count > 2 {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(dates.indices, id: \.self) { index in
              row(index, DisplayFormatters.alertResetDayAndTime(dates[index], now: now))
            }
          }
        }
      }
    }
  }

  private func row(_ index: Int, _ text: String) -> some View {
    HStack(spacing: 8) {
      Text("#\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
      Text(text).foregroundStyle(index == 0 && presentation.expiryAlert != nil ? deadlineText : Color.primary)
      if dates[index] < weeklyReset {
        Image(systemName: "clock.badge.exclamationmark")
          .foregroundStyle(.secondary)
          .accessibilityLabel("Expires before your weekly reset")
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("bankedDeadline\(index)")
  }
}

struct PopoverContentMeasurement: ViewModifier {
  func body(content: Content) -> some View {
    // Feed the reader directly from the padded content's ideal-height geometry.
    // Do not round-trip through root @State/preferences: the native menu-bar
    // host can retain the reader without propagating that state update to it.
    content
      .fixedSize(horizontal: false, vertical: true)
      .background {
        GeometryReader { geometry in
          PopoverWindowReader(contentSize: geometry.size)
        }
      }
  }
}

struct ResetCreditPresentation: Equatable {
  let countText: String
  let dates: [Date]
  let firstText: String?
  let secondText: String?
  let expiryAlert: ResetCreditExpiryAlert?

  init(resetCredits: RateLimitResetCredits, now: Date = Date(), preferences: Preferences) {
    let count = resetCredits.availableCount
    countText = "\(count) banked \(count == 1 ? "reset" : "resets") available"
    dates = resetCredits.deadlines(after: now)
    firstText = dates.first.map { DisplayFormatters.alertResetDayAndTime($0, now: now) }
    secondText = dates.dropFirst().first.map { DisplayFormatters.alertResetDayAndTime($0, now: now) }
    expiryAlert = dates.first.flatMap {
      ResetCreditExpiryPolicy.alert(expiry: $0, now: now, preferences: preferences)
    }
  }
}
