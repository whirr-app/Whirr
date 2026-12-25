import AppModel
import Foundation
import Persistence
import PlayerCore
import UIKit

/// What the car allows right now. A moving car lowers the item count; the screen sets the rest.
struct CarPlayLimits: Equatable {
  var maximumTabCount: Int
  var maximumItemCount: Int
  /// The longer edge of a row's thumbnail, in pixels.
  var imagePixelSize: Int
  var isDark: Bool
}

/// One account graph, as the car uses it. Every command and read is already bound to the
/// graph's generation, so nothing here can reach the account that replaces it.
struct CarPlayGraph {
  let generation: Int
  var start: () -> Void
  var snapshot: (CarPlayBrowseRoute) -> CarPlayBrowseSnapshot?
  var page: (CarPlayBrowseRoute, CarPlayBrowseCursor?, Int) async -> CarPlayBrowsePageResult
  var perform: (CarPlaySelection) async -> CarPlayPlaybackResult
  var selectChapter: (CarPlayChapterRow, CarPlayChapterList) -> CarPlayPlaybackResult
  var setRate: (Double) -> CarPlayPlaybackResult
  var playerState: () -> PlayerState
  var effectiveRate: (String?) -> Double
  var loadArtwork: CarPlayArtworkRequests<UIImage>.Load
  /// The destinations this graph draws. The connected graph draws all four; a podcasts-only graph
  /// has no books, so it draws Continue, Podcasts and Downloads only.
  var tabs: [CarPlayTab] = CarPlayTab.allCases
  /// Play's listen offer for a book; nil where the graph offers none.
  var listenOffer: (String) -> (any CarPlayListenOffering)? = { _ in nil }
  /// The book Resume would start, read without starting it; nil for a podcast or nothing.
  var resumeBookID: () async -> String? = { nil }
  /// Whether `itemID` is already playing, or about to: such a tap never asks.
  var isPlaybackIntended: (String) -> Bool = { _ in false }
  /// The offline start gate's rule, read during a render so an outage or a finished download
  /// re-renders the lists.
  var isUnplayableOffline: (ListeningIdentity) -> Bool = { _ in false }
  /// The Podcasts tab's smart list rows, in the phone's order; empty without smart lists.
  var smartListRows: () -> [CarPlayBrowseRow] = { [] }
  var smartListState: (Int64) -> CarPlaySmartListState = { _ in .gone }
  var openSmartList: (Int64) -> Void = { _ in }
  /// Returns once an opened list has its first rows, is gone or is closed.
  var smartListSettled: (Int64) async -> Void = { _ in }
  var closeSmartList: (Int64) -> Void = { _ in }
  /// The active smart list run, read from an observable model so the car redraws as it changes.
  var smartListRun: () -> SmartListRunModel.ActiveRun? = { nil }
  /// Ends the active run; Up Next plays next.
  var stopSmartListRun: () async -> Void = {}
}

/// The coordinator's view of the process: readiness, the current graph and the car's limits.
struct CarPlayEnvironment {
  /// Asks the runtime for a graph; safe to repeat.
  var start: () -> Void
  var rootState: () -> CarPlayRootState
  var graph: () -> CarPlayGraph?
  var presets: () -> [Double]
  var limits: () -> CarPlayLimits
}

extension CarPlayEnvironment {
  static func production(
    runtime: AppRuntime, defaults: UserDefaults = .standard, limits: @escaping () -> CarPlayLimits
  ) -> CarPlayEnvironment {
    CarPlayEnvironment(
      start: { runtime.start() },
      rootState: {
        switch runtime.readiness {
        case .starting: .starting
        case .storageUnavailable: .unlockPhone
        case .failed: .unavailable
        // A graph with no signed-in account has no car lists, and offers none of its old rows.
        case .ready: runtime.carPlayBrowse == nil ? .signedOut : .ready
        }
      },
      graph: {
        guard let composition = runtime.current, let browse = runtime.carPlayBrowse,
          let actions = runtime.carPlayActions
        else { return nil }
        let generation = actions.generation
        let player = composition.environment.dependencies.player
        let rate = composition.root.playbackRate
        let playback = composition.root.playback
        let run = composition.root.smartListRun
        var graph = CarPlayGraph(
          generation: generation,
          start: { browse.start() },
          snapshot: { browse.snapshot(for: $0) },
          page: { await browse.page($0, after: $1, generation: generation, pageSize: $2) },
          perform: { selection in
            switch selection {
            case .resumeLastPlayed: await actions.resumeLastPlayed()
            case .play(let identity, let chapter):
              await actions.play(identity: identity, chapter: chapter, generation: generation)
            case .playList(let listID):
              await actions.playList(listID: listID, generation: generation)
            case .playFromList(let listID, let identity):
              await actions.playFromList(listID: listID, identity: identity, generation: generation)
            }
          },
          selectChapter: { row, list in
            actions.selectChapter(
              row.chapter, itemID: list.itemID, episodeID: list.episodeID, generation: list.generation)
          },
          setRate: { actions.setRate($0, generation: generation) },
          playerState: { player.state },
          effectiveRate: { rate.effectiveRate(forItemID: $0) },
          loadArtwork: CarPlayArtworkLoader.load(client: composition.environment.artworkClient),
          tabs: CarPlayTabSet(composition: composition.environment.composition).tabs,
          isPlaybackIntended: { playback.isPlaybackIntended(for: $0) },
          isUnplayableOffline: { playback.isUnplayableOffline?($0.itemID, $0.episodeID) ?? false },
          smartListRows: { browse.smartListRows },
          smartListState: { browse.smartListState($0) },
          openSmartList: { browse.openSmartList($0) },
          smartListSettled: { await browse.smartListSettled($0) },
          closeSmartList: { browse.closeSmartList($0) },
          smartListRun: { run.run },
          stopSmartListRun: { await run.stop() })
        // Format offers and Resume are book-only: a podcasts-only graph leaves both unset, so
        // the car never builds a listen offer or reads a book to resume.
        if composition.environment.composition == .runtime {
          graph.listenOffer = { itemID in
            ListenOfferComposition.model(
              itemID: itemID, playback: playback, environment: composition.environment,
              leasing: actions.leased)
          }
          graph.resumeBookID = { await actions.resumeBookID() }
        }
        return graph
      },
      presets: {
        PlaybackRatePresetConfiguration.decode(
          defaults.string(forKey: ICloudSettingsSync.playbackRatePresetsKey) ?? ""
        ).rates
      },
      limits: limits)
  }
}

extension CarPlayTabSet {
  /// The tabs one graph draws: podcasts-only has no Audiobookshelf library, so no Books.
  init(composition: AppEnvironment.Composition) {
    self = composition == .podcastsOnly ? .podcastsOnly : .connected
  }
}
