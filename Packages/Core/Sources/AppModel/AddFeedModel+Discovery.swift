import Foundation
import PodcastFeeds

/// Directory discovery's presentation on top of `AddFeedModel`'s state: the two result groups,
/// their headings, and the show a preview resolves from. The stored phases stay in the primary
/// declaration.
extension AddFeedModel {
  public static var browseGenres: [String] { PodcastDirectoryGenre.names }

  public var directoryResults: [DirectoryPodcastDisplay] {
    guard case .results(let results) = directoryPhase else { return [] }
    return results.map(DirectoryPodcastDisplay.init)
  }

  public var directoryEpisodeResults: [DirectoryPodcastEpisodeDisplay] {
    guard case .results(let results) = directoryEpisodePhase else { return [] }
    return results.map(DirectoryPodcastEpisodeDisplay.init)
  }

  /// "Shows" for a typed query, the chip's own name when browsing a genre.
  public var directoryShowsHeading: String? {
    directoryResults.isEmpty ? nil : directoryShowsTitle
  }

  /// The shows group's heading once it has rows, for callers that already hold the results.
  public var directoryShowsTitle: String {
    directoryGenre ?? AddFeedSheetPresentation.directoryShowsSectionTitle
  }

  public var directoryEpisodesHeading: String? {
    guard directoryEpisodeResults.isEmpty == false else { return nil }
    return AddFeedSheetPresentation.directoryEpisodesSectionTitle
  }

  /// The show a preview can be drawn from: a show result, or the show behind an episode result.
  func directoryShowResult(for feedURL: URL) -> PodcastDirectoryResult? {
    if case .results(let results) = directoryPhase,
      let result = results.first(where: { $0.feedURL == feedURL })
    {
      return result
    }
    guard case .results(let episodes) = directoryEpisodePhase,
      let episode = episodes.first(where: { $0.feedURL == feedURL })
    else { return nil }
    return PodcastDirectoryResult(
      feedURL: episode.feedURL, title: episode.showTitle, author: nil,
      artworkURL: episode.artworkURL, episodeCount: nil)
  }

  /// The row an episode opens: its show's preview, even when the show search did not return it.
  public func directoryShowDisplay(for feedURL: URL) -> DirectoryPodcastDisplay? {
    directoryShowResult(for: feedURL).map(DirectoryPodcastDisplay.init)
  }

  /// The row a preview presents for a show result, clearing any episode an earlier tap named.
  public func directoryPreview(for show: DirectoryPodcastDisplay) -> DirectoryPodcastDisplay {
    directoryPreviewEpisode = nil
    return show
  }

  /// The show row an episode opens, remembering the episode so the preview can name it.
  /// The episode is only a label: nothing about it is fetched, played or downloaded (ADR 0004).
  public func directoryPreview(
    for episode: DirectoryPodcastEpisodeDisplay
  ) -> DirectoryPodcastDisplay? {
    guard let show = directoryShowDisplay(for: episode.feedURL) else { return nil }
    guard case .results(let episodes) = directoryEpisodePhase,
      let match = episodes.first(where: { $0.id == episode.id && $0.feedURL == episode.feedURL })
    else { return nil }
    directoryPreviewEpisode = match
    return show
  }

  /// Nil unless `feedURL` is a displayed show, or the show behind a displayed episode.
  public func directoryDetail(for feedURL: URL) -> DirectoryPodcastDetailDisplay? {
    guard let result = directoryShowResult(for: feedURL) else { return nil }
    let episodeTitle =
      directoryPreviewEpisode?.feedURL == feedURL ? directoryPreviewEpisode?.title : nil
    return DirectoryPodcastDetailDisplay(
      result: result, phase: directoryDetailPhase, episodeTitle: episodeTitle)
  }

  public var isSearchingDirectory: Bool {
    directoryPhase == .searching || directoryEpisodePhase == .searching
  }

  /// A search that has settled with nothing to show. A genre browse settles on its show phase
  /// alone, so the episode phase is idle rather than empty.
  public var isDirectorySearchEmpty: Bool {
    guard isSearchingDirectory == false, directoryFailure == nil else { return false }
    guard hasSettledResults(directoryPhase) || hasSettledResults(directoryEpisodePhase) else {
      return false
    }
    return directoryResults.isEmpty && directoryEpisodeResults.isEmpty
  }

  public var directoryFailure: AddFeedError? {
    if case .failed(let error) = directoryPhase { return error }
    if case .failed(let error) = directoryEpisodePhase { return error }
    return nil
  }

  func hasSettledResults(_ phase: DirectoryPhase) -> Bool {
    if case .results = phase { return true }
    return false
  }

  func hasSettledResults(_ phase: DirectoryEpisodePhase) -> Bool {
    if case .results = phase { return true }
    return false
  }
}

extension AddFeedModel {
  public var isCommitting: Bool { isFollowing || directoryFollowingURL != nil }

  /// Snapshot before yielding to SwiftUI. A clear or dismissal can cancel even a submission
  /// that has not started executing yet. Only ordinary terms are kept for directory retries.
  public func startSubmission(_ text: String) {
    guard !isCommitting, !isSearchingDirectory, !isLoadingPreview else { return }
    let input = PodcastSearchInput(text)
    clearQuery()
    guard input != .empty else { return }
    if case .term(let term) = input { directoryTerm = term }
    submissionTask = Task { [weak self] in
      guard !Task.isCancelled else { return }
      await self?.submit(text)
    }
  }

  /// Clears now, or while a Follow commits forgets the term at once (so the connected Search's
  /// checkbox reads unticked) and clears once the Follow settles. A plain `clearQuery()` cancels
  /// the Follow, which may then drop silently.
  public func clearQueryAfterAnyCommit() {
    guard isCommitting else {
      clearQuery()
      return
    }
    directoryTerm = nil
    clearsWhenCommitSettles = true
  }

  /// The term the connected Search's Include Podcast Directory checkbox may send to Apple, or nil
  /// when it must not be offered. Stricter than the connected Search's own link guard: anything
  /// `PodcastSearchInput` reads as an address stays with the listener's server.
  public nonisolated static func connectedSearchDirectoryTerm(for query: String) -> String? {
    guard SearchModel.isLinkShaped(query) == false,
      case .term(let term) = PodcastSearchInput(query), term.count >= 2
    else { return nil }
    return term
  }

  public func startGenre(_ genre: String) {
    guard !isCommitting else { return }
    clearQuery()
    submissionTask = Task { [weak self] in
      guard !Task.isCancelled else { return }
      await self?.searchGenre(genre)
    }
  }

  public func retryDiscovery() {
    guard directoryFailure != nil, !isCommitting, !isSearchingDirectory else { return }
    if let genre = directoryGenre {
      startGenre(genre)
    } else if let term = directoryTerm {
      submissionTask?.cancel()
      submissionTask = Task { [weak self] in
        guard !Task.isCancelled else { return }
        await self?.searchDirectory(for: term, retry: true)
      }
    }
  }
}
