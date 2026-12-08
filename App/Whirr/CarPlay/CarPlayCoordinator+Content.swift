import AppModel
import CarPlay

// MARK: - Screen content

extension CarPlayCoordinator {
  func content(for screen: CarPlayScreen, limits: CarPlayLimits) -> CarPlayListContent {
    guard let graph else { return .loading }
    let maximum = limits.maximumItemCount
    switch screen {
    case .root:
      return .rootList(CarPlayTab.allCases)
    case .tab(.continueListening):
      return .observed(graph.snapshot(.continueListening), leading: [.resume], maximumItemCount: maximum)
    case .tab(.books):
      // Under a root list the Books screen is already a level down, and an author's books would
      // leave Now Playing no place.
      let leading: [CarPlayListContent.Entry] =
        rootTemplate is CPTabBarTemplate ? [.allBooks, .authors, .series] : [.allBooks]
      return .observed(
        graph.snapshot(.recentBooks), leading: leading, header: "Recently Added", maximumItemCount: maximum)
    case .tab(.podcasts):
      return .podcasts(
        lists: graph.smartListRows(), latest: graph.snapshot(.latestEpisodes),
        shows: pagedList(.podcastShows, limits: limits), maximumItemCount: maximum)
    case .tab(.downloads):
      return .paged(pagedList(.downloads, limits: limits), maximumItemCount: maximum)
    case .list(.smartList(let id)):
      return .smartList(id: id, graph.smartListState(id), maximumItemCount: maximum)
    case .list(let route):
      return .paged(pagedList(route, limits: limits), maximumItemCount: maximum)
    case .upNext:
      return .upNext(
        run: graph.smartListRun().map(CarPlayListContent.RunSection.init), queue: graph.snapshot(.upNext),
        maximumItemCount: maximum)
    case .chapters:
      return .chapters(controls?.chapters, maximumItemCount: maximum)
    case .nowPlaying:
      return .loading
    }
  }

  func pagedList(_ route: CarPlayBrowseRoute, limits: CarPlayLimits) -> CarPlayPagedList {
    if let list = pagedLists[route] { return list }
    var capacity = limits.maximumItemCount
    if route == .podcastShows {
      capacity -= CarPlayListContent.latestEpisodeSlots(maximumItemCount: capacity)
    }
    // A car too restricted to page gets one bounded page, and the list says it is partial.
    let pageSize =
      CarPlayListLayout.pageSize(maximumItemCount: capacity, productLimit: CarPlayBrowseModel.maximumPageSize)
      ?? max(1, capacity)
    let list = CarPlayPagedList(route: route) { [graph] cursor in
      await graph?.page(route, cursor, pageSize) ?? .rejected(.staleGeneration)
    }
    pagedLists[route] = list
    list.load()
    return list
  }

  func update(_ screen: Screen, with content: CarPlayListContent) {
    let unplayable = Set(content.rows.filter(isUnplayableOffline).map(\.id))
    guard screen.content != content || screen.unplayableOffline != unplayable else { return }
    let wasUnplayable = screen.unplayableOffline
    screen.content = content
    screen.unplayableOffline = unplayable
    var items: [String: CPListItem] = [:]
    var rows: [String: CarPlayBrowseRow] = [:]
    let sections = content.sections.map { section in
      CPListSection(
        items: section.entries.map { entry -> CPListItem in
          guard case .row(let row) = entry else { return item(for: entry) }
          // An unchanged row keeps its item, and with it the car's focus and its thumbnail.
          let isUnchanged =
            screen.rows[row.id] == row && wasUnplayable.contains(row.id) == unplayable.contains(row.id)
          let item = isUnchanged ? screen.items[row.id] ?? item(for: entry) : item(for: entry)
          items[row.id] = item
          rows[row.id] = row
          return item
        }, header: section.header, sectionIndexTitle: nil)
    }
    screen.imaged = screen.imaged.filter { items[$0] != nil && items[$0] === screen.items[$0] }
    screen.items = items
    screen.rows = rows
    screen.template.emptyViewTitleVariants = content.emptyTitle.map { [$0] } ?? []
    screen.template.updateSections(sections)
  }

  func item(for entry: CarPlayListContent.Entry) -> CPListItem {
    switch entry {
    case .tab(let tab):
      return link(tab.title) { [weak self] in self?.show(.tab(tab)) }
    case .allBooks:
      return link("All Books", to: .audiobooks)
    case .authors:
      return link("Authors", to: .authors)
    case .series:
      return link("Series", to: .series)
    case .previous(let route):
      return link("Previous") { [weak self] in self?.pagedLists[route]?.showPrevious() }
    case .next(let route):
      return link("More") { [weak self] in self?.pagedLists[route]?.showNext() }
    case .playList(let listID, let name):
      return playListItem(listID: listID, name: name)
    case .stopRun(let name):
      return stopRunItem(name: name)
    case .resume:
      let item = CPListItem(text: "Resume", detailText: "Pick up where you left off")
      item.handler = { [weak self] _, completion in self?.select(.resumeLastPlayed, completion) ?? completion() }
      return item
    case .row(let row):
      if let child = row.child {
        let item = link(row.title, to: child)
        item.setDetailText(row.subtitle)
        item.isPlaying = row.isPlaying
        return item
      }
      let item = CPListItem(text: row.title, detailText: row.subtitle)
      item.isEnabled = row.isPlayable && isUnplayableOffline(row) == false
      if let progress = row.progress { item.playbackProgress = progress }
      if let identity = row.identity {
        // A list's row plays within its run; a plain play would end the run it should start.
        let selection: CarPlaySelection =
          row.listID.map { .playFromList(listID: $0, identity) } ?? .play(identity, chapter: row.chapter)
        item.handler = { [weak self] _, completion in
          self?.select(selection, completion) ?? completion()
        }
      }
      return item
    case .chapter(let row):
      let item = CPListItem(text: row.title, detailText: nil)
      item.isPlaying = row.isCurrent
      item.handler = { [weak self] _, completion in
        self?.selectChapter(row)
        completion()
      }
      return item
    }
  }

  /// A title row the offline start gate would refuse. A link row opens a list, so never.
  func isUnplayableOffline(_ row: CarPlayBrowseRow) -> Bool {
    guard row.child == nil, let identity = row.identity else { return false }
    return graph?.isUnplayableOffline(identity) ?? false
  }

  func link(_ title: String, _ action: @escaping @MainActor () -> Void) -> CPListItem {
    let item = CPListItem(text: title, detailText: nil)
    item.accessoryType = .disclosureIndicator
    item.handler = { _, completion in
      action()
      completion()
    }
    return item
  }

  func link(_ title: String, to route: CarPlayBrowseRoute) -> CPListItem {
    let item = CPListItem(text: title, detailText: nil)
    item.accessoryType = .disclosureIndicator
    item.handler = { [weak self] _, completion in self?.open(route, completion) ?? completion() }
    return item
  }

  /// Pushes a paged list once its first page has an answer. Until then the car keeps its spinner
  /// on the tapped row, which reads better than an empty list filling in.
  func open(_ route: CarPlayBrowseRoute, _ completion: @escaping () -> Void) {
    if case .smartList(let id) = route { return openSmartList(id, completion) }
    guard isConnected, graph != nil else {
      completion()
      return
    }
    let origin = navigation.top
    let tab = selectedTab
    let list = pagedList(route, limits: environment.limits())
    Task { [weak self] in
      await list.settled()
      defer { completion() }
      guard let self, self.pagedLists[route] === list else { return }
      // The listener moved on while the page was read: the push is no longer theirs.
      let stayed = self.navigation.top == origin && self.selectedTab == tab
      if stayed == false || self.show(.list(route)) == false, self.screens[.list(route)] == nil {
        self.pagedLists.removeValue(forKey: route)?.cancel()
      }
    }
  }
}
