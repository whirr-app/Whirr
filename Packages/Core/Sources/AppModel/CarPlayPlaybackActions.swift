import Persistence
import PlayerCore
import SyncEngine

/// Payload-free reasons a car command was not performed. None carries a title, an account or a
/// server identity, so a template can map each to short fixed feedback.
public enum CarPlayPlaybackRejection: Sendable, Equatable {
  /// The row or this facade belongs to a graph that has since been replaced.
  case staleGeneration
  case accountUnavailable
  case invalidSelection
  case preparationFailed
  case cancelled
  case nothingToResume
  case noActivePlayback
  case invalidChapter
  case invalidRate
  /// A smart list with nothing left to play.
  case nothingToPlay
}

/// `.accepted` means the exact selection was prepared and handed to the player, as it does for
/// `CompanionPlaybackActionResult`; it does not claim that audio started.
public enum CarPlayPlaybackResult: Sendable, Equatable {
  case accepted
  /// `.accepted` for a selection that did not name its title: a list's Play, which started this
  /// episode.
  case acceptedEpisode(ListeningIdentity)
  /// Nothing was started: the listen offer asked first. The car's
  /// completion may run now; the answer starts the selection again.
  case asked
  case rejected(CarPlayPlaybackRejection)
}

/// The car's command boundary over the account-scoped playback graph.
///
/// A car scene outlives account graphs, and its rows are built ahead of the tap. So the facade
/// holds a lease on the runtime generation it was composed in, every command names its row's
/// generation, and both are checked against the current one before and after each suspension. A
/// generation is replaced at every account boundary, so the lease needs no account key.
///
/// Starting, resuming and rate changes use the facades the Watch and Siri already use, adding no
/// second path into `PlaybackModel`.
@MainActor
public final class CarPlayPlaybackActions {
  public let generation: Int
  private let currentGeneration: @MainActor () -> Int
  private let playback: PlaybackModel
  private let player: any PlaybackControlling
  /// Whether the composition that built this facade can play at all. The account is not
  /// consulted: podcasts-only plays with no account row.
  private let canPlayPlayback: Bool
  private let selections: CompanionPlaybackActions
  private let voice: VoicePlaybackActions
  private let smartLists: SmartListServices?
  private let listStarter: (any SmartListPlaybackStarting)?

  /// Without `smartLists` and `listStarter` every list selection is `.invalidSelection`.
  public init(
    generation: Int,
    currentGeneration: @escaping @MainActor () -> Int,
    playback: PlaybackModel,
    player: any PlaybackControlling,
    canPlayPlayback: Bool,
    bookmarkStore: any PlaybackBookmarkStoring,
    smartLists: SmartListServices? = nil,
    listStarter: (any SmartListPlaybackStarting)? = nil
  ) {
    self.generation = generation
    self.smartLists = smartLists
    self.listStarter = listStarter
    self.currentGeneration = currentGeneration
    self.playback = playback
    self.player = player
    self.canPlayPlayback = canPlayPlayback
    selections = CompanionPlaybackActions(
      playback: playback, player: player, canPlayPlayback: canPlayPlayback)
    voice = VoicePlaybackActions(
      playback: playback, player: player, canPlayPlayback: canPlayPlayback,
      bookmarkStore: bookmarkStore)
  }

  /// Starts exactly the row's identity: an audiobook with no episode, a podcast with its episode,
  /// in whichever source namespace the identity names. Nothing else is ever substituted.
  public func play(
    identity: ListeningIdentity, chapter: ListeningQueueRowChapter? = nil, generation row: Int
  ) async -> CarPlayPlaybackResult {
    if let rejection = admission(row: row) { return .rejected(rejection) }
    guard let source = PodcastSourceIdentity(itemId: identity.itemID) else {
      return .rejected(.invalidSelection)
    }
    let result = await selections.start(source: source, episodeID: identity.episodeID, chapter: chapter)
    guard leaseHolds else { return .rejected(.staleGeneration) }
    return Self.startResult(result)
  }

  /// A list's Play: the episode the phone's Play starts (unfinished, priority first), beginning
  /// the list's run.
  public func playList(listID: Int64, generation row: Int) async -> CarPlayPlaybackResult {
    if let rejection = admission(row: row) { return .rejected(rejection) }
    guard let smartLists, listStarter != nil else { return .rejected(.invalidSelection) }
    guard let reading = await smartLists.currentReading(),
      (try? await smartLists.store.list(id: listID)) != nil
    else {
      return leaseHolds ? .rejected(.invalidSelection) : .rejected(.staleGeneration)
    }
    let candidate = try? await reading.topEpisodes(listID: listID, count: 1).first
    guard leaseHolds else { return .rejected(.staleGeneration) }
    guard let candidate else { return .rejected(.nothingToPlay) }
    guard
      let identity = ListeningIdentity.resolving(itemID: candidate.itemID, episodeID: candidate.episodeID)
    else { return .rejected(.invalidSelection) }
    let result = await startFromList(listID: listID, identity: identity)
    return result == .accepted ? .acceptedEpisode(identity) : result
  }

  /// A list's episode row: begins the list's run from that episode, or restarts it from there
  /// during the list's own run. A list deleted since its row was built is refused.
  public func playFromList(
    listID: Int64, identity: ListeningIdentity, generation row: Int
  ) async -> CarPlayPlaybackResult {
    if let rejection = admission(row: row) { return .rejected(rejection) }
    guard let smartLists, listStarter != nil else { return .rejected(.invalidSelection) }
    let exists = (try? await smartLists.store.list(id: listID)) != nil
    guard leaseHolds else { return .rejected(.staleGeneration) }
    guard exists else { return .rejected(.invalidSelection) }
    return await startFromList(listID: listID, identity: identity)
  }

  private func startFromList(listID: Int64, identity: ListeningIdentity) async -> CarPlayPlaybackResult {
    guard let listStarter, let episodeID = identity.episodeID,
      let source = PodcastSourceIdentity(itemId: identity.itemID)
    else { return .rejected(.invalidSelection) }
    let result = await selections.startFromList(
      listID: listID, source: source, episodeID: episodeID, starter: listStarter)
    guard leaseHolds else { return .rejected(.staleGeneration) }
    return Self.startResult(result)
  }

  private static func startResult(_ result: CompanionPlaybackActionResult) -> CarPlayPlaybackResult {
    switch result {
    case .accepted: .accepted
    case .rejected(.accountUnavailable): .rejected(.accountUnavailable)
    case .rejected(.invalidSelection): .rejected(.invalidSelection)
    case .rejected(.cancelled): .rejected(.cancelled)
    case .rejected(.preparationFailed), .rejected(.staleRequest), .rejected(.noActivePlayback),
      .rejected(.invalidPosition), .rejected(.invalidRate):
      // Only the first two can come from a start; neither means the row is wrong.
      .rejected(.preparationFailed)
    }
  }

  /// The bookmark-aware resume Siri uses, which reads the bookmark itself on a cold start.
  public func resumeLastPlayed() async -> CarPlayPlaybackResult {
    if let rejection = admission(row: generation) { return .rejected(rejection) }
    let result = await voice.resumeLastPlayed()
    guard leaseHolds else { return .rejected(.staleGeneration) }
    switch result {
    case .performed: return .accepted
    case .unavailable(.accountUnavailable): return .rejected(.accountUnavailable)
    case .unavailable(.noBookmark): return .rejected(.nothingToResume)
    case .unavailable(.noActivePlayback): return .rejected(.noActivePlayback)
    case .unavailable(.startFailed), .unavailable(.itemUnavailable), .unavailable(.noChapters),
      .unavailable(.noSleepTimer), .unavailable(.noNextChapter), .unavailable(.notBookmarkable),
      .unavailable(.alreadyBookmarked), .unavailable(.bookmarkFailed):
      // Resume reports none of the chapter or bookmark reasons.
      return .rejected(.preparationFailed)
    }
  }

  /// The book Resume would start, read without starting anything: the loaded item, else the
  /// stored bookmark. Nil for a podcast, with nothing to resume, or when the lease has gone.
  public func resumeBookID() async -> String? {
    guard admission(row: generation) == nil else { return nil }
    let target = await voice.resumeTarget()
    guard leaseHolds, let target, target.episodeID == nil else { return nil }
    return target.itemID
  }

  /// `inner`, refusing to load or play once this facade's generation has been replaced, so the
  /// car's listen offer cannot reach the next account's player.
  public func leased(_ inner: any ReaderPickUpAudio) -> any ReaderPickUpAudio {
    CarPlayLeasedPickUpAudio(inner: inner) { [weak self] in self?.leaseHolds == true }
  }

  /// Seeks to a chapter of the loaded item, as the phone's chapter sheet does. The row names the
  /// item it was listed under, so a row left over from the previous title is refused.
  public func selectChapter(
    _ chapter: PlaybackChapter, itemID: String, episodeID: String?, generation row: Int
  ) -> CarPlayPlaybackResult {
    if let rejection = admission(row: row) { return .rejected(rejection) }
    guard let item = player.state.item, item.id == itemID, item.episodeID == episodeID,
      playback.isLoaded(itemID: itemID, episodeID: episodeID)
    else { return .rejected(.noActivePlayback) }
    guard item.chapters.chapters.contains(chapter) else { return .rejected(.invalidChapter) }
    if !playback.keepMoveWhileReopening(.selectChapter(chapter)) { player.send(.selectChapter(chapter)) }
    return .accepted
  }

  public func setRate(_ rate: Double, generation row: Int) -> CarPlayPlaybackResult {
    if let rejection = admission(row: row) { return .rejected(rejection) }
    switch selections.setRate(rate) {
    case .accepted: return .accepted
    case .rejected(.accountUnavailable): return .rejected(.accountUnavailable)
    case .rejected(.invalidRate): return .rejected(.invalidRate)
    default: return .rejected(.noActivePlayback)
    }
  }

  private var leaseHolds: Bool { generation == currentGeneration() }

  private func admission(row: Int) -> CarPlayPlaybackRejection? {
    guard row == generation, leaseHolds else { return .staleGeneration }
    guard canPlayPlayback, playback.isQuiescedForLogout == false else {
      return .accountUnavailable
    }
    return nil
  }
}
