import AppModel
import Persistence

/// Up Next (both scopes) and Saved for Later (the podcasts-only Home), and the dedupe that keeps
/// Continue Listening from repeating a row Up Next already shows.
nonisolated extension PodcastsViewPresentation {
  static let upNextTitle = "Up Next"
  static let upNextHeaderHint = "Opens the full Up Next queue."
  static let upNextRowHint = "Plays this now."
  static let upNextAccessibilityID = "podcasts.upNextSection"
  /// Up Next on Home is a glance, not the queue: the first rows, then the sheet for the rest.
  static let upNextPreviewLimit = 3

  /// The queue rows Home draws. Tombstones are skipped, not counted: a row that cannot play is
  /// not a preview of what plays next, and the sheet still lists it.
  static func upNextPreview(
    _ items: [ListeningQueueItem], presentedRows: [ListeningQueueViewPresentation.Row]? = nil
  ) -> [ListeningQueueViewPresentation.Row] {
    // Removing the presenting section mid-dismissal tears down the native sheet animation.
    if let presentedRows { return presentedRows }
    return Array(
      ListeningQueueViewPresentation.rows(items.filter { $0.isTombstone == false })
        .prefix(upNextPreviewLimit))
  }

  /// Continue Listening without the entries an Up Next row already shows. A `HomeItem` names its
  /// episode by `serverItemId` + `episodeID`, which is the pair a `ListeningIdentity` exposes as
  /// `itemID` + `episodeID`; an audiobook has a nil episode on both sides.
  static func continueListening(
    _ items: [HomeItem], excluding upNext: [ListeningIdentity]
  ) -> [HomeItem] {
    guard upNext.isEmpty == false else { return items }
    return items.filter { item in
      upNext.contains { $0.itemID == item.serverItemId && $0.episodeID == item.episodeID } == false
    }
  }
}
