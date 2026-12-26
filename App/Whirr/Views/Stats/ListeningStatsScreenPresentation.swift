import ABSApi
import AppModel
import DesignSystem
import Foundation
import Persistence
import SwiftUI

/// Pure derivation behind `ListeningStatsView`.
nonisolated enum ListeningStatsScreenPresentation {
  /// Width inside the shelf margins. Leave room for seven weekday marks on every card.
  static func cardCount(width: CGFloat, regular: Bool, accessible: Bool) -> Int {
    guard regular, !accessible else { return 1 }
    if width >= 1_044 { return 3 }
    return width >= 692 ? 2 : 1
  }

  enum ChartLayout {
    case empty, stacked, paired
  }

  static func chartLayout(
    regular: Bool, width: CGFloat, typeSize: DynamicTypeSize, hasActivity: Bool
  ) -> ChartLayout {
    guard regular else { return .stacked }
    guard hasActivity else { return .empty }
    return width >= 800 && typeSize <= .xLarge ? .paired : .stacked
  }

  /// Two reading columns and a shared gutter. Use the same outside edges for every row.
  static func dashboardInset(width: CGFloat) -> CGFloat {
    max(WhirrSpacing.medium, width * 0.04, (width - 2 * pageMeasure - WhirrSpacing.medium) / 2)
  }

  /// Four weeks between month labels need roughly 36 points, including the inter-week gaps.
  static func pairedHistoryWidth(contentWidth: CGFloat) -> CGFloat? {
    let width = (contentWidth - WhirrSpacing.medium) / 2
    return width >= 504 ? width : nil
  }

  /// The widest the page's cards grow. Past it a two-column figure grid strands its figures at
  /// the card's edges and the charts stretch thin.
  static let pageMeasure = AdaptiveLayoutPresentation.readingMeasure

  /// The row inset that centres the page at `pageMeasure` on regular width. Compact width, a
  /// window narrower than the measure, and an unmeasured width all keep `baseInset`.
  static func pageHorizontalInset(
    availableWidth: CGFloat,
    horizontalSizeClass: UserInterfaceSizeClass?,
    baseInset: CGFloat
  ) -> CGFloat {
    guard horizontalSizeClass == .regular, availableWidth.isFinite, availableWidth > 0 else {
      return baseInset
    }
    return max(baseInset, (availableWidth - pageMeasure) / 2)
  }

  struct TitleRow: Equatable, Identifiable {
    let id: String
    let name: String
    let author: String?
    let duration: String
    /// Set only when the item is in the local catalogue, or, for native listening, while the show
    /// is still followed; the row is plain text otherwise, since item detail cannot resolve a
    /// title the device has never synced or a show it no longer follows.
    let item: ItemSummary?
    /// The row's bar: this title's time as a fraction of the most-listened title's, or of the
    /// most-listened title of its own kind when the rows are filtered to one tab.
    let share: Double
    /// What the split calls this title. `other` rows are in no tab.
    let kind: ListeningStatsChartsPresentation.MediaKind
    /// The cover the row's card colours from. An item the device has not catalogued is still a
    /// server item, so its own cover answers at the unversioned revision. A show no longer
    /// followed has none: its listening is device-only and must not become a server request.
    let washSubject: EditorialWashSubject?

    var accessibilityLabel: String {
      [name, author, duration].compactMap { $0 }.joined(separator: ", ")
    }
  }

  static func titleRows(
    _ titles: [ListeningStatsSnapshot.Title],
    catalogued: (String) -> ItemSummary?,
    followedShow: (String) -> ItemSummary? = { _ in nil }
  ) -> [TitleRow] {
    titleRows(titles, catalogued: catalogued, followedShow: followedShow, kind: nil, limit: nil)
  }

  /// A title with the catalogue row it resolved to, and the side that puts it on.
  private typealias Classified = (
    title: ListeningStatsSnapshot.Title, item: ItemSummary?,
    kind: ListeningStatsChartsPresentation.MediaKind
  )

  /// Rows of one kind, or every row when `kind` is nil. The bar of a filtered row is its share of
  /// that kind's leader, so a books tab is not squeezed by a podcast that has run for years.
  /// `limit` keeps the top rows of the (already largest-first) list. `catalogued` resolves a
  /// server item id; `followedShow` resolves a native title's feed fingerprint.
  static func titleRows(
    _ titles: [ListeningStatsSnapshot.Title],
    catalogued: (String) -> ItemSummary?,
    followedShow: (String) -> ItemSummary? = { _ in nil },
    kind: ListeningStatsChartsPresentation.MediaKind?,
    limit: Int?
  ) -> [TitleRow] {
    let classified: [Classified] = titles.map { title in
      let item = ListeningStatsChartsPresentation.item(
        for: title, catalogued: catalogued, followedShow: followedShow)
      return (title, item, ListeningStatsChartsPresentation.kind(of: title, item: item))
    }
    let selected = kind.map { wanted in classified.filter { $0.kind == wanted } } ?? classified
    let leader = selected.map { $0.title.seconds }.max() ?? 0
    let limited = limit.map { Array(selected.prefix(max(0, $0))) } ?? selected
    return limited.map { entry in
      let author = entry.title.author?.trimmingCharacters(in: .whitespacesAndNewlines)
      return TitleRow(
        id: entry.title.id,
        name: ListeningStatsCopy.titleName(entry.title),
        author: author?.isEmpty == false ? author : nil,
        duration: ListeningStatsSummary.durationText(seconds: entry.title.seconds),
        item: entry.item,
        share: leader > 0 ? min(max(entry.title.seconds / leader, 0), 1) : 0,
        kind: entry.kind,
        washSubject: entry.item?.washSubject ?? fallbackWashSubject(entry.title))
    }
  }

  private static func fallbackWashSubject(_ title: ListeningStatsSnapshot.Title) -> EditorialWashSubject? {
    guard case .server(let itemId) = title.source else { return nil }
    return .audiobookshelf(itemId, revision: .unversioned)
  }

  /// One day of Home's and the Stats screen's week strip.
  struct WeekDot: Equatable, Identifiable {
    let date: Date
    let initial: String
    /// Whether the day had enough listening to count toward a streak.
    let listened: Bool
    let isToday: Bool
    var id: Date { date }
  }

  static func weekDots(_ summary: ListeningStatsSummary, calendar: Calendar) -> [WeekDot] {
    let today = summary.lastSevenDays.last?.date
    return summary.lastSevenDays.map { day in
      let weekday = calendar.component(.weekday, from: day.date)
      let symbols = calendar.veryShortWeekdaySymbols
      return WeekDot(
        date: day.date,
        initial: symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : "",
        listened: day.seconds >= ListeningStatsSummary.streakThresholdSeconds,
        isToday: day.date == today)
    }
  }

  static func weekStripAccessibilityLabel(_ dots: [WeekDot]) -> String {
    ListeningStatsCopy.daysListened(dots.filter(\.listened).count, of: dots.count)
  }

  /// The weekday the chart picks out: the largest, the earliest on a tie, none for an empty week.
  static func busiestWeekday(_ totals: [ListeningStatsSummary.WeekdayTotal]) -> Int? {
    guard let peak = totals.map(\.seconds).max(), peak > 0 else { return nil }
    return totals.first { $0.seconds == peak }?.weekday
  }

  /// The unit a chart's bars and axis share. The bars' own annotations read in hours and minutes,
  /// so a bare axis of minutes ("2,000") would contradict them.
  enum ChartUnit: Equatable {
    case minutes, hours

    var name: String { self == .minutes ? "Minutes" : "Hours" }

    func value(seconds: Double) -> Double { seconds / (self == .minutes ? 60 : 3_600) }
  }

  static func chartUnit(maxSeconds: Double) -> ChartUnit {
    maxSeconds.isFinite && maxSeconds >= 2 * 3_600 ? .hours : .minutes
  }

  /// Never grouped: the axis is narrow, and "1,500 min" crowds it.
  static func chartAxisLabel(_ value: Double, unit: ChartUnit) -> String {
    guard value != 0 else { return "0" }
    let number = value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    return "\(number) \(unit == .minutes ? "min" : "hr")"
  }

  /// Home's card wears the colour of what is being listened to now. The stats themselves carry
  /// only all-time totals per title, which would paint the card one colour for good.
  static func homeCardWashSubject(continueListening: [HomeItem]) -> EditorialWashSubject? {
    continueListening.first?.washSubject
  }

  /// A bar's spoken label: the day, then the time.
  static func dayAccessibilityLabel(
    _ day: ListeningStatsSummary.DailyTotal, calendar: Calendar, locale: Locale = .autoupdatingCurrent
  ) -> String {
    let style = Date.FormatStyle(
      date: .complete, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    return "\(day.date.formatted(style)), \(ListeningStatsSummary.durationText(seconds: day.seconds))"
  }

  static func weekdayName(_ weekday: Int, calendar: Calendar, short: Bool) -> String {
    let symbols = short ? calendar.shortWeekdaySymbols : calendar.weekdaySymbols
    return symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : ""
  }

  static func weekdayAccessibilityLabel(
    _ total: ListeningStatsSummary.WeekdayTotal, calendar: Calendar
  ) -> String {
    "\(weekdayName(total.weekday, calendar: calendar, short: false)), \(ListeningStatsSummary.durationText(seconds: total.seconds))"
  }

  /// The native-listening note appears only while the figures include some, whatever the
  /// native subscriptions setting is now.
  static func footnotes(includesNativeListening: Bool) -> [String] {
    var notes = [ListeningStatsCopy.dayBoundaryFootnote]
    if includesNativeListening { notes.append(ListeningStatsCopy.nativeListeningFootnote) }
    return notes
  }

  /// Followed native shows by feed fingerprint, for resolving native titles. Empty while native
  /// subscriptions are off, so those rows stay plain text.
  static func followedShowsByFingerprint(
    _ shows: [ItemSummary], nativePodcastsEnabled: Bool
  ) -> [String: ItemSummary] {
    guard nativePodcastsEnabled else { return [:] }
    var byFingerprint: [String: ItemSummary] = [:]
    for show in shows {
      guard let fingerprint = show.podcastFeedFingerprint else { continue }
      byFingerprint[fingerprint] = byFingerprint[fingerprint] ?? show
    }
    return byFingerprint
  }
}

// MARK: - Screen states

extension ListeningStatsScreenPresentation {
  /// Which of the screen's states is showing; the screen crossfades when this changes.
  enum ContentPhase: Hashable {
    case loading
    case figures
    /// Nothing recorded yet: a settled, successful answer.
    case empty
    /// No snapshot, and the fetch failed.
    case unavailable
  }

  static func contentPhase(
    hasSummary: Bool, isRefreshing: Bool, hasRefreshed: Bool, isStale: Bool
  ) -> ContentPhase {
    if hasSummary { return .figures }
    if isRefreshing || hasRefreshed == false { return .loading }
    return isStale ? .unavailable : .empty
  }

  /// The empty state's glyph and title say which of the two it is, rather than repeating the
  /// screen's name over a generic chart.
  struct EmptyState: Equatable {
    let title: String
    let message: String
    let systemImage: String
  }

  static let retryLabel = "Try Again"

  static func emptyState(for phase: ContentPhase) -> EmptyState? {
    switch phase {
    case .empty:
      EmptyState(
        title: "No Listening Yet", message: ListeningStatsCopy.emptyMessage,
        systemImage: "chart.bar.xaxis")
    case .unavailable:
      // Not `ListeningStatsCopy.unavailableMessage`: that says to pull, and this state has a
      // button instead, since an empty placeholder is not a scroll view to pull.
      EmptyState(
        title: "Stats Unavailable", message: "Your stats couldn’t be loaded.",
        systemImage: "wifi.exclamationmark")
    case .loading, .figures:
      nil
    }
  }
}
