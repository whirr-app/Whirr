import AppModel
import Persistence

/// The Up Next sheet's composition: an active smart list run first (ADR 0016), then the queue, then
/// the Next in Series suggestion. Pure: no view, no environment.
nonisolated extension ListeningQueueSheetPresentation {
  /// The optional run section, the queue's header (only with a run), the queue's own state
  /// unchanged, and the optional series suggestion under it.
  struct Layout: Sendable, Equatable {
    let runSection: RunSection?
    let queueHeader: String?
    let content: Content
    var seriesSection: SeriesSection? = nil

    /// Whether the queue is drawn as one sectioned list rather than as the bare queue states.
    var isSectioned: Bool { runSection != nil || seriesSection != nil }
  }

  static func layout(
    content: Content, run: SmartListRunModel.ActiveRun?, series: SeriesSuccessor? = nil
  ) -> Layout {
    Layout(
      runSection: run.map(runSection(for:)),
      queueHeader: run.map { queueHeader(listName: $0.listName) }, content: content,
      seriesSection: series.flatMap(seriesSection(for:)))
  }

  // MARK: - Next in Series

  /// One text-only row offering the next book in the playing book's series, with a button that
  /// adds it to the end of Up Next. No cover: it is an offer, not a queued item.
  struct SeriesSection: Sendable, Equatable {
    let header: String
    let identity: ListeningIdentity
    let title: String
    let subtitle: String
    let addLabel: String
    let addHint: String
  }

  static func seriesSection(for successor: SeriesSuccessor) -> SeriesSection? {
    guard
      let identity = ListeningQueueActionPolicy.identity(
        itemID: successor.serverItemId, episodeID: nil, category: .audiobook)
    else { return nil }
    return SeriesSection(
      header: seriesHeader, identity: identity, title: successor.title,
      subtitle: successor.seriesLabel, addLabel: seriesAddLabel(title: successor.title),
      addHint: seriesAddHint)
  }

  static let seriesHeader = "Next in Series"
  static let seriesAddSymbol = "plus.circle"
  static func seriesAddLabel(title: String) -> String { "Add \(title) to Up Next" }
  static let seriesAddHint = "Adds it to the end of Up Next."
}
