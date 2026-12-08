import AppModel
import Persistence

/// What one car list shows, as a value. Templates are rebuilt only when this changes, which is
/// what keeps a playback tick from touching them.
struct CarPlayListContent: Equatable {
  enum Entry: Equatable {
    case tab(CarPlayTab)
    case resume
    case allBooks
    case authors
    case series
    case row(CarPlayBrowseRow)
    case chapter(CarPlayChapterRow)
    case previous(CarPlayBrowseRoute)
    case next(CarPlayBrowseRoute)
    /// Starts the list's first unfinished episode and begins its run.
    case playList(listID: Int64, name: String)
    /// Ends the active run; Up Next plays next.
    case stopRun(name: String)
  }

  /// The run Up Next leads with: the list's next episodes, each tap continuing the run.
  struct RunSection: Equatable {
    var listID: Int64
    var name: String
    var rows: [CarPlayBrowseRow]

    /// Rows for the run's upcoming episodes. Ids are namespaced apart from Up Next's own, since
    /// the same episode can be in both.
    init(_ run: SmartListRunModel.ActiveRun) {
      listID = run.listID
      name = run.listName
      rows = run.upcoming.prefix(RunSection.upcomingLimit).map { upcoming in
        CarPlayBrowseRow(
          id: "run|\(run.listID)|\(upcoming.id)",
          identity: ListeningIdentity.resolving(itemID: upcoming.itemID, episodeID: upcoming.episodeID),
          title: upcoming.title, subtitle: upcoming.showTitle, artwork: .none, listID: run.listID)
      }
    }

    init(listID: Int64, name: String, rows: [CarPlayBrowseRow]) {
      self.listID = listID
      self.name = name
      self.rows = rows
    }

    static let upcomingLimit = 3
  }

  struct Section: Equatable {
    var header: String?
    var entries: [Entry]
  }

  var sections: [Section] = []
  /// Shown in place of the rows when there are none.
  var emptyTitle: String?

  var rows: [CarPlayBrowseRow] {
    sections.flatMap(\.entries).compactMap { if case .row(let row) = $0 { row } else { nil } }
  }

  static let truncatedHeader = "More in Whirr on iPhone"
  static let loading = CarPlayListContent(emptyTitle: "Loading")
  static let latestEpisodesHeader = "New Episodes"
  static let showsHeader = "Your Shows"
  static let smartListsHeader = "Smart Lists"
  static let upNextHeader = "Up Next"

  /// The item slots the Podcasts tab keeps for new episodes. The shows beneath are paged to fit
  /// what is left, so the page controls survive the car's limit.
  static func latestEpisodeSlots(maximumItemCount: Int) -> Int {
    min(CarPlayBrowseModel.latestEpisodeLimit, max(0, maximumItemCount) / 3)
  }

  static func rootList(_ tabs: [CarPlayTab]) -> CarPlayListContent {
    CarPlayListContent(sections: [Section(entries: tabs.map(Entry.tab))])
  }

  /// An observed list: Continue, Recently Added or Up Next. `leading` rows (Resume, All Books)
  /// take item slots ahead of the content.
  static func observed(
    _ snapshot: CarPlayBrowseSnapshot?, leading: [Entry] = [], header: String? = nil, maximumItemCount: Int
  ) -> CarPlayListContent {
    guard let snapshot, case .rows(let rows) = snapshot.content else {
      return leading.isEmpty ? .loading : CarPlayListContent(sections: [Section(entries: leading)])
    }
    let layout = CarPlayListLayout(
      rows: rows, hasPrevious: false, hasNext: false, maximumItemCount: maximumItemCount - leading.count)
    var content = CarPlayListContent()
    if leading.isEmpty == false { content.sections.append(Section(entries: leading)) }
    if layout.rows.isEmpty == false {
      content.sections.append(
        Section(header: layout.isTruncated ? truncatedHeader : header, entries: layout.rows.map(Entry.row)))
    }
    if content.sections.isEmpty { content.emptyTitle = snapshot.route.emptyMessage }
    return content
  }

  static func paged(_ list: CarPlayPagedList, maximumItemCount: Int) -> CarPlayListContent {
    switch list.content {
    case .loading, .stale:
      return .loading
    case .unavailable:
      return CarPlayListContent(emptyTitle: "Couldn't load this list")
    case .page(let rows, let hasPrevious, let hasNext):
      let layout = CarPlayListLayout(
        rows: rows, hasPrevious: hasPrevious, hasNext: hasNext, maximumItemCount: maximumItemCount)
      guard layout.itemCount > 0 else { return CarPlayListContent(emptyTitle: list.route.emptyMessage) }
      var entries = layout.rows.map(Entry.row)
      if layout.showsPrevious { entries.insert(.previous(list.route), at: 0) }
      if layout.showsNext { entries.append(.next(list.route)) }
      return CarPlayListContent(
        sections: [Section(header: layout.isTruncated ? truncatedHeader : nil, entries: entries)])
    }
  }

  /// How the Podcasts tab's leading slots are shared: lists take up to half (at least one), new
  /// episodes the rest, and either takes what the other leaves unused.
  static func smartListSlots(leadingSlots: Int, listCount: Int, episodeCount: Int) -> (lists: Int, episodes: Int) {
    let budget = max(0, leadingSlots)
    let listShare = listCount > 0 && budget > 0 ? min(listCount, max(1, budget / 2)) : 0
    let episodes = min(max(0, episodeCount), budget - listShare)
    return (min(max(0, listCount), budget - episodes), episodes)
  }

  /// The Podcasts tab: smart lists and the newest unplayed episodes, then the shows. Both lead
  /// only the first page of shows, and the tab reads as empty only when everything is.
  static func podcasts(
    lists: [CarPlayBrowseRow] = [], latest: CarPlayBrowseSnapshot?, shows: CarPlayPagedList, maximumItemCount: Int
  ) -> CarPlayListContent {
    var episodes: [CarPlayBrowseRow] = []
    if case .rows(let rows) = latest?.content { episodes = rows }
    var lists = lists
    if case .page(_, true, _) = shows.content {
      episodes = []
      lists = []
    }
    let slots = smartListSlots(
      leadingSlots: latestEpisodeSlots(maximumItemCount: maximumItemCount), listCount: lists.count,
      episodeCount: episodes.count)
    lists = Array(lists.prefix(slots.lists))
    episodes = Array(episodes.prefix(slots.episodes))
    var content = paged(shows, maximumItemCount: maximumItemCount - lists.count - episodes.count)
    guard lists.isEmpty == false || episodes.isEmpty == false else { return content }
    for index in content.sections.indices where content.sections[index].header == nil {
      content.sections[index].header = showsHeader
    }
    if episodes.isEmpty == false {
      content.sections.insert(Section(header: latestEpisodesHeader, entries: episodes.map(Entry.row)), at: 0)
    }
    if lists.isEmpty == false {
      content.sections.insert(Section(header: smartListsHeader, entries: lists.map(Entry.row)), at: 0)
    }
    content.emptyTitle = nil
    return content
  }

  /// A smart list's screen: Play, then its leading rows in the list's order.
  static func smartList(id: Int64, _ state: CarPlaySmartListState, maximumItemCount: Int) -> CarPlayListContent {
    switch state {
    case .loading, .list(_, nil):
      return .loading
    case .gone:
      return CarPlayListContent(emptyTitle: "This list is no longer available")
    case .list(let name, let snapshot?):
      guard case .rows(let rows) = snapshot.content, rows.isEmpty == false else {
        return CarPlayListContent(emptyTitle: CarPlayBrowseRoute.smartList(id: id).emptyMessage)
      }
      let layout = CarPlayListLayout(
        rows: rows, hasPrevious: false, hasNext: false, maximumItemCount: maximumItemCount - 1)
      var content = CarPlayListContent(sections: [Section(entries: [.playList(listID: id, name: name)])])
      if layout.rows.isEmpty == false {
        let isTruncated = layout.isTruncated || snapshot.isPartial
        content.sections.append(
          Section(header: isTruncated ? truncatedHeader : nil, entries: layout.rows.map(Entry.row)))
      }
      return content
    }
  }

  /// Up Next: the run first when one is active, with its Stop row, then the queue under its own
  /// header. Empty only when there is neither.
  static func upNext(
    run: RunSection?, queue: CarPlayBrowseSnapshot?, maximumItemCount: Int
  ) -> CarPlayListContent {
    guard let run else { return observed(queue, maximumItemCount: maximumItemCount) }
    let runRows = Array(run.rows.prefix(max(0, maximumItemCount - 1)))
    let runSection = Section(
      header: "Playing from \(run.name)", entries: runRows.map(Entry.row) + [.stopRun(name: run.name)])
    let leading = runSection.entries.count
    guard case .rows(let rows) = queue?.content, rows.isEmpty == false else {
      return CarPlayListContent(sections: [runSection])
    }
    let layout = CarPlayListLayout(
      rows: rows, hasPrevious: false, hasNext: false, maximumItemCount: maximumItemCount - leading)
    var content = CarPlayListContent(sections: [runSection])
    if layout.rows.isEmpty == false {
      content.sections.append(
        Section(header: layout.isTruncated ? truncatedHeader : upNextHeader, entries: layout.rows.map(Entry.row)))
    }
    return content
  }

  static func chapters(_ list: CarPlayChapterList?, maximumItemCount: Int) -> CarPlayListContent {
    guard let list, list.rows.isEmpty == false else { return CarPlayListContent(emptyTitle: "No chapters") }
    guard list.rows.count > maximumItemCount, maximumItemCount > 0 else {
      return CarPlayListContent(sections: [Section(entries: list.rows.map(Entry.chapter))])
    }
    // More chapters than the car lists: keep the window around the current one, so the chapter
    // being heard and its neighbours are always reachable.
    let current = list.rows.firstIndex(where: \.isCurrent) ?? 0
    let start = min(max(0, current - maximumItemCount / 2), list.rows.count - maximumItemCount)
    let window = list.rows[start..<(start + maximumItemCount)]
    return CarPlayListContent(sections: [Section(header: truncatedHeader, entries: window.map(Entry.chapter))])
  }
}
