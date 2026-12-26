import CoreSupport
import Foundation
import Observation
import Persistence
import SyncEngine

public enum ListeningQueueCopy {
  public static let loading = "Loading Up Next…"
  public static let empty = "Up Next is empty."
  public static let editFailed = "Couldn't update Up Next. Try again."
  public static let cleared = "Up Next cleared"
  public static let undoFailed = "Couldn't restore Up Next."
  public static let playingNext = "Playing Next"
  private static let playsAfterPrefix = "Plays after "

  /// The Play Next confirmation. While a smart list runs, Play Next queues behind it (ADR 0016), so
  /// the copy names the list instead of promising the episode is next.
  public static func playNextConfirmation(afterList listName: String?) -> String {
    guard let listName, listName.isEmpty == false else { return playingNext }
    return playsAfterPrefix + listName
  }

  /// What Play Next plays after while the listener has chosen "Start Up Next when this chapter
  /// ends": passed where a list's name would be, so the confirmation reads "Plays after this
  /// chapter". A list run and a playing audiobook never coexist (ADR 0016 §4).
  public static let thisChapter = "this chapter"

  /// What Play Next plays after, for `playNextConfirmation(afterList:)`: the running list, else
  /// the playing chapter when Up Next starts at its end, else nothing.
  public static func playNextPlaysAfter(listName: String?, upNextAfterChapter: Bool) -> String? {
    listName ?? (upNextAfterChapter ? thisChapter : nil)
  }

  /// Whether `message` is a Play Next confirmation in either form, for the banner's icon match.
  public static func isPlayNextConfirmation(_ message: String) -> Bool {
    message == playingNext || message.hasPrefix(playsAfterPrefix)
  }
  public static let addedToUpNext = "Added to Up Next"
  /// For the idempotent append. Not "Added to Up Next", since nothing was added.
  public static let alreadyInUpNext = "Already in Up Next"
  public static let chapterAddedToUpNext = "Chapter added to Up Next"

  public static func chaptersAddedToUpNext(_ count: Int) -> String {
    count == 1 ? chapterAddedToUpNext : "\(count) chapters added to Up Next"
  }
  /// For a queued book whose extent changed: a chapter replaced it, or it replaced a chapter.
  public static let upNextUpdated = "Up Next updated"

  /// What a whole-title Add to Up Next confirms, from what the store did. One mapping for the
  /// item menus, the show screen and the episode card.
  public static func addToUpNextConfirmation(_ outcome: ListeningQueueAppendOutcome) -> String {
    switch outcome {
    case .appended: addedToUpNext
    case .replaced: upNextUpdated
    case .alreadyQueued: alreadyInUpNext
    }
  }
}

/// The two lines of an Up Next row, shared by the phone's sheet and CarPlay. A chapter row is
/// named by its chapter, with the book it belongs to on the second line.
public enum ListeningQueueRowText {
  public static let untitledChapter = "Chapter"

  /// The episode's own title without its leading number, or the chapter's name. A book row keeps
  /// its title as stored: only an episode's title is in a numbered family.
  public static func primary(_ item: ListeningQueueItem) -> String {
    guard let chapter = item.chapter else { return episodeTitle(item)?.title ?? item.primaryTitle }
    return chapterTitle(chapter)
  }

  /// Nil when the row has no second line. An episode's show line leads with its number
  /// ("Ep 247 · The Rest Is Politics: US"), since the row has no date line to carry it.
  public static func secondary(_ item: ListeningQueueItem) -> String? {
    guard item.chapter != nil else { return item.secondaryTitle.isEmpty ? nil : showLine(item) }
    return item.secondaryTitle.isEmpty ? item.primaryTitle : "\(item.primaryTitle) · \(item.secondaryTitle)"
  }

  /// `secondary(_:)` as VoiceOver should read it ("Episode 247, The Rest Is Politics: US").
  public static func spokenSecondary(_ item: ListeningQueueItem) -> String? {
    guard item.chapter == nil, item.secondaryTitle.isEmpty == false,
      let number = episodeTitle(item)?.number
    else { return secondary(item) }
    return PodcastCopy.spokenNumbered(item.secondaryTitle, episodeNumber: number)
  }

  /// The title, byline and lifted episode number the player opens with for this row, as it has
  /// them once loaded: an episode's stripped title, its show and its number, kept apart because
  /// the page and the mini player place the number differently; a book's own title and author.
  public static func playerSeedLines(_ item: ListeningQueueItem)
    -> (title: String, author: String, episodeNumber: Int?)
  {
    guard let numbered = episodeTitle(item), item.chapter == nil else {
      return (item.primaryTitle, item.secondaryTitle, nil)
    }
    return (numbered.title, item.secondaryTitle, numbered.number)
  }

  /// The row's title with its number lifted out; nil unless the row is a whole episode. The queue
  /// keeps the raw title, and a number the store knew is not carried on the row, so this uses the
  /// title's own prefix.
  private static func episodeTitle(_ item: ListeningQueueItem) -> NumberedEpisodeTitle? {
    guard item.identity.episodeID != nil, item.chapter == nil else { return nil }
    return NumberedEpisodeTitle(item.primaryTitle)
  }

  private static func showLine(_ item: ListeningQueueItem) -> String {
    PodcastCopy.numbered(item.secondaryTitle, episodeNumber: episodeTitle(item)?.number)
  }

  private static func chapterTitle(_ chapter: ListeningQueueChapter) -> String {
    let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return title.isEmpty ? untitledChapter : title
  }
}

/// The universal Up Next queue's observable state over a mixed audiobook/podcast-episode order.
/// Beyond projecting `ListeningQueueReading` it owns the clear/undo command state: the transient
/// restore token has to outlive the queue sheet's view identity, since the sheet is reconstructed
/// freely while the player stays presented.
@MainActor
@Observable
public final class ListeningQueueModel {
  public enum State: Sendable, Equatable {
    case loading
    case empty
    case loaded

    public var copyText: String {
      switch self {
      case .loading: ListeningQueueCopy.loading
      case .empty: ListeningQueueCopy.empty
      case .loaded: ""
      }
    }
  }

  /// How long the Undo affordance lives after `clear()` commits, measured against the injected
  /// clock (never a real sleep).
  public static let clearUndoLifetime: TimeInterval = 10

  private struct ClearUndoOffer {
    let token: ListeningQueueRestoreToken
    let expiresAt: Date
  }

  public private(set) var state: State = .loading
  public private(set) var items: [ListeningQueueItem] = []
  public private(set) var actionErrorMessage: String?

  /// The book after the one playing in its series, offered under the queue. Filtered against the
  /// live queue on every emission rather than re-read: hidden while the queue loads, while the book
  /// is already queued, and when it is the book playing.
  public var seriesSuggestion: SeriesSuccessor? {
    guard let successor = seriesSuccessor, state != .loading,
      successor.serverItemId != seriesBaseItemID,
      items.contains(where: {
        $0.identity.episodeID == nil && $0.identity.itemID == successor.serverItemId
      }) == false
    else { return nil }
    return successor
  }

  /// Whether the post-clear Undo affordance is still live. Expiry is evaluated on read against the
  /// injected clock rather than scheduled, so there is nothing to cancel.
  public var canUndoClear: Bool {
    guard let clearUndoOffer else { return false }
    return clock.now() < clearUndoOffer.expiresAt
  }

  private let storing: any ListeningQueueStoring
  private let seriesSuccessors: any SeriesSuccessorReading
  private let clock: any SyncClock
  private var seriesSuccessor: SeriesSuccessor?
  private var seriesBaseItemID: String?
  private var clearUndoOffer: ClearUndoOffer?
  @ObservationIgnored private var observationTask: Task<Void, Never>?

  public init(
    reading: any ListeningQueueReading = NoOpListeningQueueStore(),
    storing: any ListeningQueueStoring = NoOpListeningQueueStore(),
    seriesSuccessors: any SeriesSuccessorReading = NoOpSeriesSuccessorReading(),
    clock: any SyncClock = SystemSyncClock()
  ) {
    self.storing = storing
    self.seriesSuccessors = seriesSuccessors
    self.clock = clock
    let stream = reading.observeQueue()
    observationTask = Task { [weak self] in
      for await items in stream {
        guard let self else { return }
        self.items = items
        self.state = items.isEmpty ? .empty : .loaded
        self.actionErrorMessage = nil
      }
    }
  }

  deinit {
    observationTask?.cancel()
  }

  public func append(identity: ListeningIdentity) async {
    await perform { _ = try await storing.append(identity: identity) }
  }

  public func insertNext(identity: ListeningIdentity) async {
    await perform { try await storing.insertNext(identity: identity) }
  }

  /// One row, named by `ListeningQueueItem.id`: a book may have several chapter rows.
  public func remove(rowID: Int64) async {
    await perform { try await storing.remove(rowID: rowID) }
  }

  public func move(rowID: Int64, to position: Int) async {
    await perform { try await storing.move(rowID: rowID, to: position) }
  }

  /// Immediate and never confirmed. Retains the token the emptied sheet's Undo needs.
  public func clear() async {
    do {
      let token = try await storing.clear()
      clearUndoOffer = ClearUndoOffer(
        token: token, expiresAt: clock.now().addingTimeInterval(Self.clearUndoLifetime))
      actionErrorMessage = nil
    } catch {
      clearUndoOffer = nil
      actionErrorMessage = ListeningQueueCopy.editFailed
    }
  }

  /// Restores the exact cleared order. An expired, consumed, or stale offer restores nothing and
  /// reports one message, never a partial rebuild.
  public func undoClear() async {
    guard canUndoClear, let offer = clearUndoOffer else {
      clearUndoOffer = nil
      actionErrorMessage = ListeningQueueCopy.undoFailed
      return
    }
    clearUndoOffer = nil
    do {
      try await storing.restore(token: offer.token)
      actionErrorMessage = nil
    } catch {
      actionErrorMessage = ListeningQueueCopy.undoFailed
    }
  }

  /// Reads the series successor of the audiobook playing; anything else clears it. A failed read
  /// clears quietly: the suggestion is an offer, not an edit, so it never reports an error. A read
  /// that finishes after a later refresh began is dropped.
  public func refreshSeriesSuggestion(nowPlaying: ListeningIdentity?) async {
    guard let nowPlaying, nowPlaying.source == .audiobook(itemID: nowPlaying.itemID) else {
      seriesBaseItemID = nil
      seriesSuccessor = nil
      return
    }
    let baseItemID = nowPlaying.itemID
    if seriesBaseItemID != baseItemID { seriesSuccessor = nil }
    seriesBaseItemID = baseItemID
    let successor: SeriesSuccessor?
    do {
      successor = try await seriesSuccessors.successor(afterItem: baseItemID)
    } catch {
      Self.log.error(
        "Series successor read failed: \(String(describing: type(of: error)), privacy: .public)")
      successor = nil
    }
    guard seriesBaseItemID == baseItemID else { return }
    seriesSuccessor = successor
  }

  public func dismissActionError() {
    actionErrorMessage = nil
  }

  private static let log = CoreLogging.logger(category: "ListeningQueue")

  /// Any later queue mutation makes the clear snapshot stale. The store would reject the token on
  /// its revision anyway, so the offer is retired here rather than offering an Undo that fails.
  private func perform(_ edit: () async throws -> Void) async {
    do {
      try await edit()
      clearUndoOffer = nil
    } catch {
      actionErrorMessage = ListeningQueueCopy.editFailed
    }
  }
}
