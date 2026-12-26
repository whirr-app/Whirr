import ABSApi
import AppModel
import DesignSystem
import Persistence
import PlayerCore
import SwiftUI
import SyncEngine

// Sheets read `player.state` lazily inside their own presented content (never in `body`), so a
// sheet re-rendering while open stays isolated to the sheet and never re-runs the page. Within a
// sheet, a list reads only values derived from the playhead (`PlayheadDerivedValueReader`), so
// the open list does not rebuild on every engine tick either.

struct PlayerChaptersSheet: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let itemID: String
  let episodeID: String?
  let player: any PlaybackControlling
  let playback: PlaybackModel
  let finishedStatus: FinishedStatusStore
  let fallbackChapterMap: PlaybackChapterMap?
  /// The item's bookmarks, shown behind the sheet's Chapters | Bookmarks switch.
  var bookmarksModel: AudioBookmarksModel? = nil
  let actions: ItemActionsModel
  @Binding var isPresented: Bool

  /// The live chapters and the playing one, written by the reader only when they change.
  @State private var live = LiveChapters(hasLiveItem: false, chapters: [], currentIndex: nil)

  private struct LiveChapters: Equatable {
    var hasLiveItem: Bool
    var chapters: [PlayerCore.PlaybackChapter]
    var currentIndex: Int?
  }

  /// Runs in the reader's body, never this sheet's: `player.state` and the displayed position
  /// republish on every engine tick.
  private func readLiveChapters() -> LiveChapters {
    let item = ExpandedPlayerPresentation.livePlayerItem(
      itemID: itemID, episodeID: episodeID, loadedItemID: playback.loadedItemID,
      loadedEpisodeID: playback.loadedEpisodeID, playerItem: player.state.item)
    let chapters = (item?.chapters ?? fallbackChapterMap)?.chapters ?? []

    return LiveChapters(
      hasLiveItem: item != nil, chapters: chapters,
      currentIndex: ChapterSelectorPresentation.currentIndex(in: chapters, at: readPosition()))
  }

  private func readPosition() -> Double {
    playback.displayedPositionSeconds(itemID: itemID, episodeID: episodeID, persisted: 0)
  }

  private func readListPosition() -> Double {
    playback.listPositionSeconds(itemID: itemID, episodeID: episodeID, persisted: 0)
  }

  private var queueChapter: ((ChapterQueueAction, ListeningQueueChapter) -> Void)? {
    guard ChapterQueueAction.isOffered(playingEpisodeID: episodeID) else { return nil }
    return { [actions, itemID] action, chapter in
      Task {
        switch action {
        case .playNext: await actions.playNext(itemID: itemID, chapter: chapter)
        case .addToUpNext: await actions.addToUpNext(itemID: itemID, chapter: chapter)
        }
      }
    }
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PlayerChaptersSheet")
    #endif
    // The finished flag belongs to the library item; an episode's own finished state is not it.
    let isFinished = episodeID == nil && finishedStatus.isFinished(itemID)
    return ChapterSelectorSheet(
      chapters: live.chapters, currentChapterIndex: live.currentIndex, isFinished: isFinished,
      readListPosition: readListPosition, bookmarksModel: bookmarksModel,
      onSelectBookmark: { bookmark in
        // The same route as the item-detail chapter jump: seek the loaded item, or start it first.
        Task {
          await playback.startOrSeek(itemID: itemID, toGlobalOffset: bookmark.time)
        }
        isPresented = false
      },
      onQueueChapter: queueChapter,
      onQueueChapters: queueChapter == nil
        ? nil
        : { [actions, itemID] chapters in
          Task { await actions.addToUpNext(itemID: itemID, chapters: chapters) }
        },
      onSelect: { chapter in
        if live.hasLiveItem {
          if !playback.keepMoveWhileReopening(.selectChapter(chapter)) { player.send(.selectChapter(chapter)) }
        } else {
          Task {
            await playback.startOrSeek(
              itemID: itemID, toGlobalOffset: chapter.start, episodeID: episodeID)
          }
        }
        isPresented = false
      }
    )
    .background { PlayheadDerivedValueReader(value: $live, read: readLiveChapters) }
    // The player's own banner sits under this sheet, so the confirmation is shown here too.
    .queueFeedbackBanner(
      message: actions.queueFeedbackMessage, onDismiss: { actions.dismissQueueFeedback() })
  }
}

/// The item-detail History tab's section in its own presentation, so one place decides what a past
/// session looks like and what tapping it does. `ItemDetailHistorySection` draws a plain stack
/// (the detail screen scrolls it as page content), so this sheet supplies the scrolling.
struct PlayerHistorySheet: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let historyModel: ItemHistoryModel?
  /// Builds the book from the chapters the host already chooses for the transcript. Called once on
  /// appearance, not in the host's `.sheet` closure: the live chapters come from `player.state`,
  /// which carries the playhead, so building it there rebuilds the open list on every engine tick.
  /// No accent is passed: the host's `themedSheet` sets `\.coverAccent`.
  let makeBook: () -> ItemDetailHistoryBook
  let itemID: String
  let playback: PlaybackModel
  @Binding var isPresented: Bool

  @State private var book: ItemDetailHistoryBook?

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PlayerHistorySheet")
    #endif
    ItemDetailHistorySheet(
      historyModel: historyModel,
      book: book ?? .none,
      onSelectPosition: { position in
        Task {
          await playback.startOrSeek(itemID: itemID, toGlobalOffset: position)
        }
        isPresented = false
      },
      onClose: { isPresented = false }
    )
    .accessibilityIdentifier(PlayerAccessibilityID.historySheet)
    .onAppear {
      if book == nil { book = makeBook() }
    }
    // The session that just ended is the one a listener is most likely looking for, and only a
    // drained refresh can see it. The model's construction walk skips the upload drain.
    .task { await historyModel?.refresh() }
  }
}

struct PlayerUpNextSheet: View {
  let model: ListeningQueueModel
  let coverClient: any ArtworkServing
  let playback: PlaybackModel
  let navigation: NavigationModel
  let onPlayNowCommitted: (PlayerMetadataSeed) -> Void
  /// Raises an episode's card over the player. Without it an episode opens its show instead.
  var onOpenEpisode: ((NavigationModel.PodcastEpisodeRef) -> Void)? = nil
  var style: ListeningQueueSheet.Style = .sheet
  var inlineCanvas: AmbientCanvas?
  var paletteService: CoverPaletteService? = nil
  var followedShowArtworkSources: FollowedShowArtworkSources? = nil
  /// False while the inline queue is closed but kept mounted.
  var isShown = true
  @Binding var isPresented: Bool

  var body: some View {
    ListeningQueueSheet(
      model: model,
      coverClient: coverClient,
      playback: playback,
      onOpen: { identity, category in
        let destination = ListeningQueueSheetPresentation.openDestination(
          identity: identity, category: category)
        if case .episodeCard(let ref) = destination, let onOpenEpisode {
          onOpenEpisode(ref)
          return
        }
        ListeningQueueSheetPresentation.closeQueue(&isPresented)
        navigation.revealFromPlayer(
          PodcastNavigationPresentation.route(itemID: identity.itemID, category: category))
        navigation.collapsePlayer()
      },
      onDismiss: { ListeningQueueSheetPresentation.closeQueue(&isPresented) },
      onPlayNowCommitted: onPlayNowCommitted,
      style: style,
      inlineCanvas: inlineCanvas,
      paletteService: paletteService,
      followedShowArtworkSources: followedShowArtworkSources,
      isShown: isShown
    )
  }
}

struct PlayerSleepTimerSheet: View {
  static let compactDetents: Set<PresentationDetent> = [.custom(SleepTimerSheetDetent.self), .large]

  let player: any PlaybackControlling
  /// A cold launch's restored book's stored chapters, nil once it loads or for any other item.
  /// They stand in for the live map so the Chapters mode is offered before anything has played.
  var restoredChapters: PlaybackChapterMap? = nil
  var restoredPosition: () -> Double = { 0 }
  /// Loads the restored book paused, so a chapter timer has an engine to run on.
  var loadRestoredBook: () async -> Bool = { true }

  /// Measured once on appearance, not read in `body`: `state` carries the playhead, so a read here
  /// would rebuild the sheet on every engine tick.
  @State private var maximumChapters: Int?

  var body: some View {
    SleepTimerSheet(maximumChapters: maximumChapters) { duration in
      guard case .endOfChapters = duration, restoredChapters != nil else {
        player.send(.setSleepTimer(duration))
        return
      }
      Task {
        guard await loadRestoredBook() else { return }
        player.send(.setSleepTimer(duration))
      }
    }
    .onAppear {
      let state = player.state
      maximumChapters = SleepTimerSheetChapters.maximumChapters(
        live: state.item?.chapters, livePosition: state.globalPosition,
        isEpisode: state.item?.episodeID != nil,
        restored: restoredChapters, restoredPosition: restoredPosition)
    }
  }
}

/// What `ExpandedPlayerView` needs to host an episode's card from View Details: the card's model
/// factory, and the palette service its artwork draws from. Bundled so the page's memberwise
/// initialiser gains one defaulted property rather than two.
struct PlayerEpisodeCardDependencies {
  let makeModel: (String, String) -> PodcastEpisodeCardModel
  let paletteService: CoverPaletteService
  var transcriptCoordinator: EpisodeTranscriptCoordinator? = nil
}

/// The episode card over the player delegates to the same shared host as the library shell. The
/// player supplies its own model factory and leaving actions, while the card resolves its own play
/// accent from its wash and the shared host owns sheet presentation.
struct PlayerEpisodeCardSheet: View {
  let ref: NavigationModel.PodcastEpisodeRef
  let dependencies: PlayerEpisodeCardDependencies
  let coverClient: any ArtworkServing
  let navigation: NavigationModel
  let playback: PlaybackModel
  let host: PodcastEpisodeCardHost

  var body: some View {
    PodcastEpisodeCardSheet(
      itemID: ref.itemID,
      episodeID: ref.episodeID,
      coverClient: coverClient,
      paletteService: dependencies.paletteService,
      navigation: navigation,
      playback: playback,
      makeModel: { dependencies.makeModel(ref.itemID, ref.episodeID) },
      host: host,
      transcriptCoordinator: dependencies.transcriptCoordinator
    )
  }
}
