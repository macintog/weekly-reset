import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
  let entries: [QuotaSourceEntry]
  let isRefreshing: Bool
  var display: MenuDisplay = .indicator

  init(entries: [QuotaSourceEntry], isRefreshing: Bool, display: MenuDisplay = .indicator) {
    self.entries = entries
    self.isRefreshing = isRefreshing
    self.display = display
  }

  init(state: MonitorState, isRefreshing: Bool, display: MenuDisplay = .indicator) {
    let sourceState: QuotaSourceState
    switch state {
    case .idle: sourceState = .idle
    case .loading: sourceState = .loading(lastKnown: nil)
    case let .ready(snapshot): sourceState = .ready(snapshot)
    case let .failed(message): sourceState = .failed(message: message, lastKnown: nil)
    }
    self.entries = [
      QuotaSourceEntry(id: .codex, state: sourceState, sourcePath: "", lastSuccess: state.snapshot?.checkedAt)
    ]
    self.isRefreshing = isRefreshing
    self.display = display
  }

  private var singleEntry: QuotaSourceEntry? {
    entries.count == 1 ? entries.first : nil
  }

  private var singleState: MonitorState {
    singleEntry?.state.toMonitorState ?? .idle
  }

  private var singlePresentation: MenuBarLimitPresentation {
    MenuBarLimitPresentation(state: singleState)
  }

  private var multiPresentation: MenuBarMultiLimitPresentation {
    MenuBarMultiLimitPresentation(entries: entries)
  }

  var body: some View {
    Group {
      if entries.count >= 2 {
        multiBody
      } else {
        singleBody
      }
    }
    .opacity(isRefreshing ? 0.72 : 1)
    .help(Self.tooltip(for: entries, now: Date()))
    .accessibilityIdentifier("menuBarStatusLabel")
    .accessibilityLabel(accessibilityTitle)
    .accessibilityValue(entries.count >= 2 ? multiPresentation.accessibilityValue : singlePresentation.accessibilityValue)
  }

  private var accessibilityTitle: String {
    if let single = singleEntry {
      return "\(single.displayName) weekly remaining"
    }
    return "Weekly quota remaining"
  }

  @ViewBuilder
  private var singleBody: some View {
    if let snapshot = singleState.snapshot {
      let percent = DisplayFormatters.percentage(snapshot.remainingPercent)
      switch display {
      case .indicator: singleGlyph
      case .percentage: Text(percent).monospacedDigit()
      case .both: Label { Text(percent).monospacedDigit() } icon: { singleGlyph }.labelStyle(.titleAndIcon)
      }
    } else if case .failed = singleState {
      Image(systemName: "exclamationmark.triangle")
    } else {
      Image(systemName: "ellipsis.circle")
    }
  }

  @ViewBuilder
  private var multiBody: some View {
    if multiPresentation.allUnavailable {
      Image(systemName: "exclamationmark.triangle")
    } else if multiPresentation.hasAnyReading {
      let percent = multiPresentation.tightestPercentText ?? "—"
      switch display {
      case .indicator:
        multiGlyph
      case .percentage:
        Text(percent).monospacedDigit()
      case .both:
        Label { Text(percent).monospacedDigit() } icon: { multiGlyph }.labelStyle(.titleAndIcon)
      }
    } else {
      Image(systemName: "ellipsis.circle")
    }
  }

  private var singleGlyph: Image { Image(nsImage: MenuBarLimitGlyphImage.image(for: singlePresentation)) }
  private var multiGlyph: Image { Image(nsImage: MenuBarMultiGlyphImage.image(for: multiPresentation)) }

  static func tooltip(
    for entries: [QuotaSourceEntry],
    now: Date,
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    if entries.count == 1, let only = entries.first {
      return tooltip(for: only.state.toMonitorState, now: now, calendar: calendar, locale: locale)
    }

    guard !entries.isEmpty else { return "Checking" }

    return entries.map { entry in
      multiLineTooltip(for: entry, now: now, calendar: calendar, locale: locale)
    }.joined(separator: "\n")
  }

  private static func multiLineTooltip(
    for entry: QuotaSourceEntry,
    now: Date,
    calendar: Calendar,
    locale: Locale
  ) -> String {
    switch entry.state {
    case .idle, .loading(nil):
      return "\(entry.displayName): Checking"
    case let .loading(lastKnown?):
      return "\(entry.displayName): \(DisplayFormatters.percentage(lastKnown.remainingPercent)) weekly (refreshing)"
    case let .signedOut(_, lastKnown):
      if let lastKnown {
        return "\(entry.displayName): Signed out · Last \(DisplayFormatters.percentage(lastKnown.remainingPercent)) · Run agy login"
      }
      return "\(entry.displayName): Signed out · Run agy login"
    case let .failed(_, lastKnown):
      if let lastKnown {
        return "\(entry.displayName): Unavailable · Last \(DisplayFormatters.percentage(lastKnown.remainingPercent))"
      }
      return "\(entry.displayName): Unavailable"
    case let .ready(snapshot):
      let weekly = "\(DisplayFormatters.percentage(snapshot.remainingPercent)) weekly"
      let reset = DisplayFormatters.countdown(until: snapshot.resetsAt, now: now)
        .map { "Resets in \($0)" } ?? "Awaiting reset"
      var parts = ["\(entry.displayName): \(weekly)", reset]
      if let usageSource = UsageSourcePresentation.derive(from: snapshot) {
        if let short = snapshot.shortWindow, short.isExhausted,
           let shortReset = DisplayFormatters.shortWindowTooltipResetText(
             short.resetsAt, now: now, calendar: calendar, locale: locale
           ) {
          parts.append("\(usageSource.status) (\(shortReset))")
        } else {
          parts.append(usageSource.status)
        }
      } else if let short = snapshot.shortWindow {
        parts.append("5h \(DisplayFormatters.percentage(short.remainingPercent))")
      }
      return parts.joined(separator: " · ")
    }
  }

  static func tooltip(
    for state: MonitorState,
    now: Date,
    calendar: Calendar = .autoupdatingCurrent,
    locale: Locale = .autoupdatingCurrent
  ) -> String {
    let presentation = MenuBarLimitPresentation(state: state)
    guard let snapshot = state.snapshot else { return presentation.accessibilityValue }
    let weekly = "\(DisplayFormatters.percentage(snapshot.remainingPercent)) weekly remaining"
    let reset = DisplayFormatters.countdown(until: snapshot.resetsAt, now: now)
      .map { "Resets in \($0)" } ?? "Awaiting reset"
    var lines = ["\(weekly) · \(reset)"]

    if let usageSource = UsageSourcePresentation.derive(from: snapshot) {
      if let short = snapshot.shortWindow, short.isExhausted,
         let shortReset = DisplayFormatters.shortWindowTooltipResetText(
           short.resetsAt, now: now, calendar: calendar, locale: locale
         ) {
        let shortPhrase = shortReset.hasPrefix("Resets ")
          ? "5-hour limit " + shortReset.prefix(1).lowercased() + shortReset.dropFirst()
          : "5-hour limit · \(shortReset)"
        lines.append("\(usageSource.status) · \(shortPhrase)")
      } else {
        lines.append("\(usageSource.status) · \(usageSource.detail)")
      }
    } else if let short = snapshot.shortWindow {
      lines.append("\(DisplayFormatters.percentage(short.remainingPercent)) of 5-hour limit remaining")
    }

    return lines.joined(separator: "\n")
  }
}

struct MenuBarLimitPresentation: Equatable {
  let band: QuotaIndicatorBand
  let filledCells: Int
  let accessibilityValue: String

  init(state: MonitorState, isShortWindowBlocking: Bool = false) {
    switch state {
    case .idle, .loading:
      band = .unknown
      filledCells = 0
      accessibilityValue = "Checking"
    case let .ready(snapshot):
      filledCells = QuotaIndicatorSlots.filledSlots(forRemainingPercent: snapshot.remainingPercent)
      let baseBand = QuotaIndicatorBand(filledSlots: filledCells)
      band = isShortWindowBlocking ? .alarm : baseBand
      let base = "\(DisplayFormatters.percentage(snapshot.remainingPercent)) weekly remaining"
      if let usageSource = UsageSourcePresentation.derive(from: snapshot) {
        accessibilityValue = "\(base). \(usageSource.detail). \(usageSource.status)."
      } else {
        accessibilityValue = base
      }
    case .failed:
      band = .failed
      filledCells = 0
      accessibilityValue = "Unavailable"
    }
  }
}

struct MenuBarMultiRowPresentation: Equatable {
  let source: QuotaSourceID
  let steps9: Int
  let band: QuotaIndicatorBand
  let isDimmed: Bool
}

struct MenuBarMultiLimitPresentation: Equatable {
  let rows: [MenuBarMultiRowPresentation]
  let tightestPercentText: String?
  let hasAnyReading: Bool
  let allUnavailable: Bool
  let accessibilityValue: String

  static func fractionalSteps9(forRemainingPercent remainingPercent: Double) -> Int {
    QuotaIndicatorSlots.filledSlots(forRemainingPercent: remainingPercent)
  }

  static func rowBand(remainingPercent: Double, isShortWindowBlocking: Bool) -> QuotaIndicatorBand {
    if isShortWindowBlocking {
      return .alarm
    }
    return QuotaIndicatorSlots.band(forRemainingPercent: remainingPercent)
  }

  init(entries: [QuotaSourceEntry]) {
    let displayed = Array(entries.prefix(2))
    self.rows = displayed.map { entry in
      switch entry.state {
      case .idle, .loading(nil):
        return MenuBarMultiRowPresentation(source: entry.id, steps9: 0, band: .unknown, isDimmed: false)
      case let .loading(lastKnown?):
        return MenuBarMultiRowPresentation(
          source: entry.id,
          steps9: Self.fractionalSteps9(forRemainingPercent: lastKnown.remainingPercent),
          band: .unknown,
          isDimmed: true
        )
      case let .ready(snapshot):
        return MenuBarMultiRowPresentation(
          source: entry.id,
          steps9: Self.fractionalSteps9(forRemainingPercent: snapshot.remainingPercent),
          band: Self.rowBand(remainingPercent: snapshot.remainingPercent, isShortWindowBlocking: entry.isShortWindowBlocking),
          isDimmed: false
        )
      case let .signedOut(_, lastKnown), let .failed(_, lastKnown):
        if let lastKnown {
          return MenuBarMultiRowPresentation(
            source: entry.id,
            steps9: Self.fractionalSteps9(forRemainingPercent: lastKnown.remainingPercent),
            band: .unknown,
            isDimmed: true
          )
        }
        return MenuBarMultiRowPresentation(source: entry.id, steps9: 0, band: .failed, isDimmed: true)
      }
    }

    let tightest = LimitMonitor.tightestEntry(in: displayed)
    self.tightestPercentText = tightest?.state.snapshot.map { DisplayFormatters.percentage($0.remainingPercent) }
    self.hasAnyReading = displayed.contains { $0.state.displaySnapshot != nil }
    self.allUnavailable = !displayed.isEmpty && displayed.allSatisfy { $0.state.isUnavailable }

    let summaries: [String] = displayed.map { entry in
      if let snapshot = entry.state.snapshot {
        let base = "\(entry.displayName) \(DisplayFormatters.percentage(snapshot.remainingPercent)) weekly remaining"
        if let usageSource = UsageSourcePresentation.derive(from: snapshot) {
          return "\(base), \(usageSource.status)"
        }
        return base
      }
      if entry.state.isSignedOut {
        return "\(entry.displayName) signed out"
      }
      if entry.state.isUnavailable {
        return "\(entry.displayName) unavailable"
      }
      return "\(entry.displayName) checking"
    }
    self.accessibilityValue = summaries.isEmpty ? "Checking" : summaries.joined(separator: ". ")
  }
}

enum MenuBarLimitGlyphImage {
  // The percentage and tooltip can change without changing any of the nine
  // cells. Keep just the current glyph, drawn at the destination scale.
  @MainActor private static var last: (cells: Int, band: QuotaIndicatorBand, image: NSImage)?

  @MainActor
  static func image(for presentation: MenuBarLimitPresentation) -> NSImage {
    if let last, last.cells == presentation.filledCells, last.band == presentation.band {
      return last.image
    }
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      draw(presentation)
      return true
    }
    image.isTemplate = presentation.band == .healthy || presentation.band == .unknown
    last = (presentation.filledCells, presentation.band, image)
    return image
  }

  private static func draw(_ presentation: MenuBarLimitPresentation) {
    let color = color(for: presentation.band)
    let outlineColor = NSColor.labelColor
    let emptyOutlineColor = outlineColor.withAlphaComponent(0.36)
    let cellWidth: CGFloat = 4
    let cellHeight: CGFloat = 3.6
    let slant: CGFloat = 1.05
    let gapX: CGFloat = 1.25
    let gapY: CGFloat = 1.6
    let origin = CGPoint(x: 1.8, y: 2.6)

    for index in 0..<9 {
      let row = index / 3
      let column = index % 3
      let x = origin.x + CGFloat(column) * (cellWidth + gapX)
      let y = origin.y + CGFloat(2 - row) * (cellHeight + gapY)
      let path = cellPath(
        x: x,
        y: y,
        width: cellWidth,
        height: cellHeight,
        slant: slant
      )

      if isFilledCell(index, filledCells: presentation.filledCells) {
        color.setFill()
        path.fill()
        outlineColor.setStroke()
      } else {
        emptyOutlineColor.setStroke()
      }

      path.lineWidth = 0.7
      path.stroke()
    }
  }

  static func color(for band: QuotaIndicatorBand) -> NSColor {
    switch band {
    case .unknown, .healthy:
      return .labelColor
    case .caution:
      return .systemOrange
    case .alarm, .failed:
      return .systemRed
    }
  }

  static func isFilledCell(_ index: Int, filledCells: Int) -> Bool {
    index >= 9 - filledCells
  }

  static func cellPath(
    x: CGFloat,
    y: CGFloat,
    width: CGFloat,
    height: CGFloat,
    slant: CGFloat
  ) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: CGPoint(x: x, y: y))
    path.line(to: CGPoint(x: x + width, y: y))
    path.line(to: CGPoint(x: x + width + slant, y: y + height))
    path.line(to: CGPoint(x: x + slant, y: y + height))
    path.close()
    return path
  }
}

enum MenuBarMultiGlyphImage {
  @MainActor private static var last: (rows: [MenuBarMultiRowPresentation], image: NSImage)?

  @MainActor
  static func image(for presentation: MenuBarMultiLimitPresentation) -> NSImage {
    if let last, last.rows == presentation.rows {
      return last.image
    }
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
      draw(presentation.rows)
      return true
    }
    image.isTemplate = presentation.rows.allSatisfy { $0.band == .healthy || $0.band == .unknown }
    last = (presentation.rows, image)
    return image
  }

  private static func draw(_ rows: [MenuBarMultiRowPresentation]) {
    let outlineColor = NSColor.labelColor
    let emptyOutlineColor = outlineColor.withAlphaComponent(0.36)
    let cellWidth: CGFloat = 4.0
    let cellHeight: CGFloat = 6.0
    let slant: CGFloat = 1.75
    let gapX: CGFloat = 1.0
    let gapY: CGFloat = 2.0
    let originX: CGFloat = 1.125
    let bottomOriginY: CGFloat = 2.0

    for (rowIndex, row) in rows.prefix(2).enumerated() {
      let y = bottomOriginY + CGFloat(1 - rowIndex) * (cellHeight + gapY)
      let baseFill = MenuBarLimitGlyphImage.color(for: row.band)
      let fillColor = row.isDimmed ? baseFill.withAlphaComponent(0.36) : baseFill
      let filledStroke = row.band == .healthy
        ? (row.isDimmed ? emptyOutlineColor : outlineColor)
        : fillColor

      for column in 0..<3 {
        let x = originX + CGFloat(column) * (cellWidth + gapX)
        let cellSteps = max(0, min(3, row.steps9 - column * 3))
        let fullPath = MenuBarLimitGlyphImage.cellPath(
          x: x, y: y, width: cellWidth, height: cellHeight, slant: slant
        )

        if cellSteps == 3 {
          fillColor.setFill()
          fullPath.fill()
          filledStroke.setStroke()
          fullPath.lineWidth = 0.65
          fullPath.stroke()
        } else if cellSteps > 0 {
          emptyOutlineColor.setStroke()
          fullPath.lineWidth = 0.65
          fullPath.stroke()

          let fraction = CGFloat(cellSteps) / 3.0
          let partialPath = MenuBarLimitGlyphImage.cellPath(
            x: x, y: y, width: cellWidth * fraction, height: cellHeight, slant: slant
          )
          fillColor.setFill()
          partialPath.fill()
          filledStroke.setStroke()
          partialPath.lineWidth = 0.45
          partialPath.stroke()
        } else {
          emptyOutlineColor.setStroke()
          fullPath.lineWidth = 0.65
          if row.band == .failed {
            let pattern: [CGFloat] = [1.5, 1.2]
            fullPath.setLineDash(pattern, count: pattern.count, phase: 0)
          }
          fullPath.stroke()
        }
      }
    }
  }
}
