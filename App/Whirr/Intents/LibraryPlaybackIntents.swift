import AppIntents
import AppModel
import Foundation
import Persistence
import SyncEngine

@available(iOS 27.0, *)
@UnionValue
enum LibraryAudioItem {
  case podcastShow(PodcastShowEntity)
  case podcastEpisode(PodcastEpisodeEntity)
  case audiobook(BookEntity)

  var key: String {
    switch self {
    case .audiobook(let book): return book.id
    case .podcastShow(let show): return show.id
    case .podcastEpisode(let episode): return episode.id
    }
  }
}

@available(iOS 27.0, *)
@AppEnum(schema: .audio.playbackAttributes)
enum LibraryPlaybackAttribute: String {
  case shuffle
  case `repeat`
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}

@available(iOS 27.0, *)
@AppEnum(schema: .audio.queueInsertionLocation)
enum LibraryQueueLocation: String {
  case next
  case tail
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.next: "Play Next", .tail: "Play Last"]
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct LibraryWarmupResult: TransientAppEntity {
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Audio Queue") }
}

@available(iOS 27.0, *)
@AppIntent(schema: .audio.playAudio)
struct PlayAudioIntent: AudioPlaybackIntent {
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
  static var supportedModes: IntentModes { .background }
  var audioEntity: LibraryAudioItem
  var playbackAttributes: Set<LibraryPlaybackAttribute>
  var warmupAudioQueueResult: LibraryWarmupResult?
  var queueLocation: LibraryQueueLocation?

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let response = try await LibraryDiscovery.shared.play(audioEntity.key, location: queueLocation)
    return .result(dialog: response)
  }
}

@available(iOS 27.0, *)
extension LibraryDiscovery {
  func play(_ id: String, location: LibraryQueueLocation?) async throws -> IntentDialog {
    let router = SiriPlaybackIntentRuntime.router
    let token = epoch
    guard let entry = try await rows(ids: [id]).first,
      let graph, router.isBound, token == epoch
    else { throw LibraryFailure.unavailable }
    let playable = try await selection(entry, graph: graph, token: token)
    guard token == epoch, admitted, let source = PodcastSourceIdentity(itemId: playable.itemID) else {
      throw LibraryFailure.unavailable
    }
    if let location {
      guard let queue = router.voiceQueue else { throw LibraryFailure.unavailable }
      do {
        switch location {
        case .next:
          _ = try await queue.playNext(itemID: playable.itemID, episodeID: playable.episodeID)
          return "Playing next."
        case .tail:
          let outcome = try await queue.addToUpNext(itemID: playable.itemID, episodeID: playable.episodeID)
          if case .alreadyQueued = outcome { return "Already in Up Next." }
          return "Added to Up Next."
        }
      } catch { throw LibraryFailure.unavailable }
    }
    let result = await router.play(selection: CompanionSelection(source: source, episodeID: playable.episodeID))
    try SiriPlaybackIntentResponse.make(for: result, success: .resuming).throwIfUnavailable()
    return "Resuming playback."
  }

  private func selection(_ row: SpotlightLibraryEntry, graph: Graph, token: UUID) async throws -> SpotlightLibraryEntry
  {
    switch row.kind {
    case .book, .episode: return row
    case .ebook, .author, .series: throw LibraryFailure.unavailable
    case .show: break
    }
    let reader = graph.resolver.reader
    let account = graph.resolver.accountID
    var entries = try await reader.entries(accountID: account, itemID: row.itemID)
    if !entries.contains(where: { $0.kind == .episode }), account != nil, row.feedFingerprint == nil {
      guard token == epoch, admitted, entries.contains(where: { $0.kind == .show }) else {
        throw LibraryFailure.unavailable
      }
      if case .unreachable? = graph.connectivity?.reachability { throw LibraryFailure.unavailable }
      do { _ = try await graph.refresh.refresh(itemID: row.itemID) } catch { throw LibraryFailure.unavailable }
      guard token == epoch, admitted else { throw LibraryFailure.unavailable }
      entries = try await reader.entries(accountID: account, itemID: row.itemID)
    }
    guard let episode = LibraryEntityResolver.pickEpisode(entries), episode.feedFingerprint == row.feedFingerprint
    else { throw LibraryFailure.unavailable }
    return episode
  }
}
