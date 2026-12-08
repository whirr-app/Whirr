import Foundation
import Persistence

/// A smart list's screen as the car shows it.
public enum CarPlaySmartListState: Sendable, Equatable {
  /// The lists or the sources have not reported yet.
  case loading
  /// `snapshot` is nil until the open list's first reading arrives.
  case list(name: String, snapshot: CarPlayBrowseSnapshot?)
  /// Deleted, or no smart list source is available: the screen has nothing to show.
  case gone
}

/// The car's smart lists: the Podcasts tab's section and the open lists' screens.
///
/// Three independent observations, each dropped with the model at a generation change: the
/// sources and the lists; one summary per list the section can show, keyed by list id; and one
/// per open list screen. A source change rebuilds the reading and re-opens both keyed sets on it.
/// The reading leaves out hidden episodes and collapses twins, so counts match the phone's.
extension CarPlayBrowseModel {
  /// The most lists the Podcasts tab can show: New Episodes' whole leading budget.
  public static let smartListLimit = latestEpisodeLimit

  /// The open list's screen. Reading it is what lets a list deleted on the phone leave the car.
  public func smartListState(_ id: Int64) -> CarPlaySmartListState {
    guard smartListServices != nil else { return .gone }
    guard let smartListSources else { return .loading }
    guard smartListSources.isAvailable else { return .gone }
    guard let smartLists else { return .loading }
    guard let list = smartLists.first(where: { $0.id == id }) else { return .gone }
    return .list(name: list.name, snapshot: openSmartListSnapshots[id])
  }

  /// Starts observing a list's screen; idempotent. Pair with `closeSmartList(_:)`.
  public func openSmartList(_ id: Int64) {
    guard smartListServices != nil, openSmartListIDs.insert(id).inserted else { return }
    openSmartListTasks[id] = observeOpenList(id)
  }

  /// Returns once the open list has its first reading, is gone, or is closed.
  public func smartListSettled(_ id: Int64) async {
    if isSettled(id) { return }
    await withCheckedContinuation { openSmartListWaiters[id, default: []].append($0) }
  }

  public func closeSmartList(_ id: Int64) {
    openSmartListIDs.remove(id)
    openSmartListTasks.removeValue(forKey: id)?.cancel()
    openSmartListSnapshots[id] = nil
    resumeWaiters(id)
  }

  func startSmartLists() {
    guard let services = smartListServices else { return }
    let sources = services.observeSources()
    smartListTasks.append(
      Task { [weak self] in
        for await state in sources {
          guard let self else { return }
          self.apply(state, services: services)
        }
      })
    let runs = services.runs.observeCurrent()
    smartListTasks.append(
      Task { [weak self] in
        for await record in runs {
          guard let self else { return }
          self.activeRunListID = record?.listId
          self.publishSmartListRows()
        }
      })
  }

  // MARK: - Sources and lists

  private func apply(_ state: SmartListSourceState, services: SmartListServices) {
    let previous = smartListSources
    smartListSources = state
    guard state.isAvailable else {
      smartListListsTask?.cancel()
      smartListListsTask = nil
      smartListReading = nil
      smartLists = nil
      cancelSummaries()
      for task in openSmartListTasks.values { task.cancel() }
      openSmartListTasks = [:]
      openSmartListSnapshots = [:]
      publishSmartListRows()
      resumeSettledWaiters()
      return
    }
    guard previous?.nativeEnabled != state.nativeEnabled || smartListReading == nil else { return }
    smartListReading = services.makeReading(state.nativeEnabled)
    cancelSummaries()
    // The open screens keep their ids and read again on the new reading.
    for task in openSmartListTasks.values { task.cancel() }
    openSmartListTasks = [:]
    for id in openSmartListIDs { openSmartListTasks[id] = observeOpenList(id) }
    if smartListListsTask == nil {
      let lists = services.store.observeLists()
      smartListListsTask = Task { [weak self] in
        for await lists in lists {
          guard let self else { return }
          self.handle(lists)
        }
      }
    } else if let smartLists {
      handle(smartLists)
    }
  }

  private func handle(_ lists: [SmartList]) {
    smartLists = lists
    let shown = Set(lists.prefix(Self.smartListLimit).map(\.id))
    for id in smartListSummaryTasks.keys where shown.contains(id) == false {
      smartListSummaryTasks.removeValue(forKey: id)?.cancel()
      smartListSummaries[id] = nil
    }
    if let reading = smartListReading {
      for id in shown where smartListSummaryTasks[id] == nil {
        smartListSummaryTasks[id] = observeSummary(id, reading: reading)
      }
    }
    publishSmartListRows()
    resumeSettledWaiters()
  }

  private func cancelSummaries() {
    for task in smartListSummaryTasks.values { task.cancel() }
    smartListSummaryTasks = [:]
    smartListSummaries = [:]
  }

  // MARK: - Summaries

  private func observeSummary(_ id: Int64, reading: SmartListEpisodesReading) -> Task<Void, Never> {
    let stream = reading.observeEpisodes(listID: id, limit: SmartListsModel.previewLimit)
    return Task { [weak self] in
      for await snapshot in stream {
        guard let self, Task.isCancelled == false else { return }
        self.smartListSummaries[id] = snapshot
        self.publishSmartListRows()
      }
    }
  }

  private func publishSmartListRows() {
    let lists = smartListSources?.isAvailable == true ? smartLists ?? [] : []
    let rows = lists.prefix(Self.smartListLimit).map { list in
      Self.summaryRow(list, smartListSummaries[list.id], isPlaying: list.id == activeRunListID)
    }
    if rows != smartListRows { smartListRows = rows }
  }

  /// The list's name over its count and the next episode it will play, as the phone's row reads:
  /// the first unfinished of its leading rows.
  static func summaryRow(_ list: SmartList, _ snapshot: SmartListSnapshot?, isPlaying: Bool) -> CarPlayBrowseRow {
    let next = snapshot?.episodes.first { $0.isFinished == false }
    let pictured = next ?? snapshot?.episodes.first
    return CarPlayBrowseRow(
      id: "smartlist|\(list.id)", identity: nil, title: list.name,
      subtitle: snapshot.map { summaryText($0, next: next) },
      artwork: pictured.map(artwork) ?? .none, child: .smartList(id: list.id), isPlaying: isPlaying)
  }

  private static func summaryText(_ snapshot: SmartListSnapshot, next: SmartListEpisode?) -> String {
    let count = snapshot.matchCount ?? snapshot.episodes.count
    guard count > 0 else { return "No episodes" }
    let episodes = count == 1 ? "1 episode" : "\(count) episodes"
    guard let next else { return episodes }
    return "\(episodes) · Next: \(NumberedEpisodeTitle(next.title).title)"
  }

  private static func artwork(_ episode: SmartListEpisode) -> CarPlayArtworkReference {
    episode.artworkURL.map { .feed(itemID: episode.itemID, url: $0, feedURL: episode.artworkFeedURL) }
      ?? .item(id: episode.itemID, updatedAt: episode.showServerUpdatedAt)
  }

  // MARK: - Open lists

  /// The list's leading rows in its order, with played rows when the list includes them.
  private func observeOpenList(_ id: Int64) -> Task<Void, Never>? {
    guard let reading = smartListReading else { return nil }
    let stream = reading.observeEpisodes(listID: id, limit: Self.maximumPageSize)
    let generation = generation
    let now = now
    return Task { [weak self] in
      for await snapshot in stream {
        guard let self, Task.isCancelled == false else { return }
        let today = now()
        let rows = snapshot.episodes.map { episode in
          Self.row(
            episode.homeEpisode, now: today, id: "smartlist|\(id)|\(episode.id)", listID: id)
        }
        let next = CarPlayBrowseSnapshot(
          generation: generation, route: .smartList(id: id), content: .rows(rows),
          isPartial: snapshot.hasMore)
        if self.openSmartListSnapshots[id] != next { self.openSmartListSnapshots[id] = next }
        self.resumeWaiters(id)
      }
    }
  }

  private func isSettled(_ id: Int64) -> Bool {
    switch smartListState(id) {
    case .loading: false
    case .gone: true
    case .list(_, let snapshot): snapshot != nil || openSmartListIDs.contains(id) == false
    }
  }

  private func resumeSettledWaiters() {
    for id in Array(openSmartListWaiters.keys) where isSettled(id) { resumeWaiters(id) }
  }

  private func resumeWaiters(_ id: Int64) {
    guard let waiters = openSmartListWaiters.removeValue(forKey: id) else { return }
    for waiter in waiters { waiter.resume() }
  }
}
