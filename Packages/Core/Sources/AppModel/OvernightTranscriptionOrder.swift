import AdSkip
import Foundation
import Persistence

/// Which downloaded episodes overnight transcription takes tonight, and in what order:
/// the player's episode, then Up Next in queue order, then
/// started episodes by when they were last played, then the rest by newest published. Finished
/// episodes count only from the player or Up Next.
public enum OvernightTranscriptionOrder {
  /// - Parameters:
  ///   - candidates: downloaded, analysable episodes whose transcript is not complete.
  ///   - playing: the episode loaded in the player, if any.
  ///   - upNext: the live queue in order; audiobooks and episodes not among `candidates` drop out.
  ///   - startedTonight: episodes a filler session already ran on tonight. They count toward
  ///     `episodeCap` and stay in the list so a partly done one resumes.
  ///   - episodeCap: the most episodes a night may start.
  public static func episodes(
    candidates: [AdSkipEpisodeIdentity], playing: ListeningIdentity?, upNext: [ListeningIdentity],
    hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint],
    startedTonight: Set<AdSkipEpisodeIdentity>, episodeCap: Int
  ) -> [AdSkipEpisodeIdentity] {
    var ordered: [AdSkipEpisodeIdentity] = []
    func take(_ identity: AdSkipEpisodeIdentity) {
      if ordered.contains(identity) == false { ordered.append(identity) }
    }
    func matching(_ listening: ListeningIdentity) -> [AdSkipEpisodeIdentity] {
      guard let episodeID = listening.episodeID else { return [] }
      return candidates.filter { $0.itemID == listening.itemID && $0.episodeID == episodeID }
    }

    if let playing { matching(playing).forEach(take) }
    upNext.flatMap(matching).forEach(take)

    let rest = candidates.filter { hints[$0]?.isFinished != true }
    rest.filter { hints[$0]?.isInProgress == true }
      .sorted { isPlayedMoreRecently($0, $1, hints) }
      .forEach(take)
    rest.sorted { isPublishedMoreRecently($0, $1, hints) }.forEach(take)

    var newAllowed = max(0, episodeCap - startedTonight.count)
    return ordered.filter { identity in
      if startedTonight.contains(identity) { return true }
      guard newAllowed > 0 else { return false }
      newAllowed -= 1
      return true
    }
  }

  /// Unknown dates sort last; ties keep `candidates` order (the reader's stable identity order).
  private static func isPlayedMoreRecently(
    _ lhs: AdSkipEpisodeIdentity, _ rhs: AdSkipEpisodeIdentity,
    _ hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint]
  ) -> Bool {
    (hints[lhs]?.lastPlayedAt ?? .distantPast) > (hints[rhs]?.lastPlayedAt ?? .distantPast)
  }

  private static func isPublishedMoreRecently(
    _ lhs: AdSkipEpisodeIdentity, _ rhs: AdSkipEpisodeIdentity,
    _ hints: [AdSkipEpisodeIdentity: AdSkipOvernightHint]
  ) -> Bool {
    (hints[lhs]?.publishedAt ?? .distantPast) > (hints[rhs]?.publishedAt ?? .distantPast)
  }
}
