import AppModel
import CarPlay
import Observation
import PlayerCore

/// One car scene's templates and navigation.
///
/// Owns no playback or data: lists come from the current graph's browse model, taps go to its
/// action facade, and Now Playing is the system's shared template. It owns what only a scene can:
/// which templates exist, the stack, and ending every tap's completion once.
@MainActor
final class CarPlayCoordinator {
  final class Screen {
    let template: CPListTemplate
    var content: CarPlayListContent?
    var items: [String: CPListItem] = [:]
    var rows: [String: CarPlayBrowseRow] = [:]
    /// Rows disabled because they can't play offline, compared like `content`, since the rows
    /// themselves don't change when the network goes.
    var unplayableOffline: Set<String> = []
    var imaged: Set<String> = []

    init(title: String) {
      template = CPListTemplate(title: title, sections: [])
    }
  }

  private struct RootKey: Equatable {
    let state: CarPlayRootState
    let generation: Int?
    let layout: CarPlayRootLayout?
  }

  /// Thumbnails held for the lists a listener can move between without a new read.
  private static let artworkCapacity = 80

  let environment: CarPlayEnvironment
  let interface: any CarPlayInterface
  private let nowPlaying: any CarPlayNowPlayingSurface
  private let selections = CarPlaySelectionOperations()

  private(set) var isConnected = false
  private var rootKey: RootKey?
  var rootTemplate: CPTemplate?
  private(set) var graph: CarPlayGraph?
  var navigation = CarPlayNavigation()
  var screens: [CarPlayScreen: Screen] = [:]
  var pagedLists: [CarPlayBrowseRoute: CarPlayPagedList] = [:]
  private var artwork: CarPlayArtworkRequests<UIImage>?
  var selectedTab = CarPlayTab.continueListening
  var controls: CarPlayNowPlayingControls?
  private var lastSelection: CarPlaySelection?
  var alertIsShown = false
  /// Play's listen offer while it asks or finds.
  var listenOffer: CarPlayListenOfferRun?
  /// How long a find may run before the car resumes; shortened in tests.
  var findDeadline = CarPlayListenOfferCopy.findDeadline
  private var renderEpoch = 0

  init(
    environment: CarPlayEnvironment, interface: any CarPlayInterface,
    nowPlaying: any CarPlayNowPlayingSurface
  ) {
    self.environment = environment
    self.interface = interface
    self.nowPlaying = nowPlaying
  }

  // MARK: - Scene lifecycle

  /// Puts a root on screen before returning, as the connection callback requires, and fills it
  /// in afterwards. Connecting never starts playback.
  func connect() {
    guard isConnected == false else { return }
    isConnected = true
    nowPlaying.onChapters = { [weak self] in self?.show(.chapters) }
    nowPlaying.onUpNext = { [weak self] in self?.show(.upNext) }
    nowPlaying.onRate = { [weak self] in self?.cycleRate() }
    environment.start()
    refresh()
    track { [weak self] in self?.renderPlayer() }
  }

  /// Ends every wait and releases the scene's templates and thumbnails. Playback is left as it
  /// is: whether audio pauses when the car goes away is the audio route's decision.
  func disconnect() {
    guard isConnected else { return }
    isConnected = false
    discardGraph()
    nowPlaying.detach()
    rootKey = nil
    rootTemplate = nil
  }

  /// The car's restrictions or appearance changed.
  func limitsChanged() { refresh() }

  /// Memory is short: drop every thumbnail, then ask again for the ones on screen.
  func purgeArtwork() {
    artwork?.purge()
    for screen in screens.values { screen.imaged = [] }
    refresh()
  }

  /// The car put `template` on top: a push or pop finished, the listener went back, or the
  /// system opened Now Playing itself.
  func appeared(_ template: CPTemplate) {
    guard isConnected else { return }
    if template === nowPlaying.template {
      navigation.appeared(.nowPlaying)
    } else if template === rootTemplate {
      navigation.appeared(.root)
    } else if let screen = screens.first(where: { $0.value.template === template })?.key {
      if case .tab(let tab) = screen, navigation.stack.contains(screen) == false {
        // A tab bar child: still the root level, now showing this tab.
        selectedTab = tab
        navigation.appeared(.root)
      } else {
        navigation.appeared(screen)
      }
    }
    releaseHiddenScreens()
    refresh()
  }

  // MARK: - Rendering

  private func track(_ body: @escaping @MainActor () -> Void) {
    withObservationTracking {
      body()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self, self.isConnected else { return }
        self.track(body)
      }
    }
  }

  /// Renders and follows what the render read. A direct call matters as much as a change: a
  /// list pushed since the last render is read here for the first time, and would otherwise
  /// never be followed.
  private func refresh() {
    renderEpoch += 1
    let epoch = renderEpoch
    withObservationTracking {
      render()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        // An older registration is covered by the newer one.
        guard let self, self.isConnected, self.renderEpoch == epoch else { return }
        self.refresh()
      }
    }
  }

  private func render() {
    guard isConnected else { return }
    let limits = environment.limits()
    let state = environment.rootState()
    let current = state == .ready ? environment.graph() : nil
    let key = RootKey(
      // Ready without a graph is the moment between a replacement and its lists.
      state: state == .ready && current == nil ? .starting : state,
      generation: current?.generation,
      layout: current.map {
        CarPlayRootLayout(maximumTabCount: limits.maximumTabCount, tabs: $0.tabs)
      })
    if key != rootKey { rebuildRoot(key, graph: current) }
    for (screen, entry) in screens { update(entry, with: content(for: screen, limits: limits)) }
    leaveDeletedSmartLists()
    updateNowPlayingButtons()
    requestArtwork(limits)
  }

  private func renderPlayer() {
    guard isConnected, let graph else { return }
    let state = graph.playerState()
    let next = CarPlayNowPlayingControls(
      state: state, effectiveRate: graph.effectiveRate(state.item?.id), presets: environment.presets(),
      generation: graph.generation)
    if next != controls {
      controls = next
      updateNowPlayingButtons()
      if let chapters = screens[.chapters] {
        update(chapters, with: content(for: .chapters, limits: environment.limits()))
      }
    }
    if let failure = selections.lateFailure(in: state) { apply(CarPlayFeedback(failure)) }
  }

  private func updateNowPlayingButtons() {
    guard let graph else {
      nowPlaying.show(CarPlayNowPlayingButtons())
      return
    }
    var hasQueue = false
    if case .rows(let rows) = graph.snapshot(.upNext)?.content { hasQueue = rows.isEmpty == false }
    // A run leads Up Next with its Stop row, so Up Next has something to show.
    if graph.smartListRun() != nil { hasQueue = true }
    nowPlaying.show(
      CarPlayNowPlayingButtons(
        showsChapters: controls?.chapters != nil, showsRate: controls?.nextRate != nil, showsUpNext: hasQueue))
  }

  private func rebuildRoot(_ key: RootKey, graph: CarPlayGraph?) {
    discardGraph()
    rootKey = key
    self.graph = graph
    let root: CPTemplate
    if let graph, let layout = key.layout {
      graph.start()
      artwork = CarPlayArtworkRequests(capacity: Self.artworkCapacity, load: graph.loadArtwork)
      switch layout {
      case .tabs(let tabs):
        let templates = tabs.map { tab in
          let screen = Screen(title: tab.title)
          screen.template.tabTitle = tab.title
          screen.template.tabImage = UIImage(systemName: Self.symbol(for: tab))
          screens[.tab(tab)] = screen
          return screen.template
        }
        selectedTab = tabs.first ?? .continueListening
        root = CPTabBarTemplate(templates: templates)
      case .list:
        let screen = Screen(title: "Whirr")
        screens[.root] = screen
        root = screen.template
      }
    } else {
      let status = CPListTemplate(title: "Whirr", sections: [])
      if let message = key.state.message {
        status.emptyViewTitleVariants = [message.title]
        status.emptyViewSubtitleVariants = [message.detail]
      }
      root = status
    }
    rootTemplate = root
    interface.setRoot(root)
    renderPlayer()
  }

  /// Everything that belonged to the outgoing graph: its waits, reads, thumbnails and templates.
  private func discardGraph() {
    selections.cancelAll()
    endListenOffer()
    artwork?.purge()
    artwork = nil
    for list in pagedLists.values { list.cancel() }
    pagedLists = [:]
    for id in heldSmartLists { graph?.closeSmartList(id) }
    screens = [:]
    navigation.reset()
    controls = nil
    graph = nil
    lastSelection = nil
    if alertIsShown {
      alertIsShown = false
      interface.dismissAlert()
    }
    nowPlaying.show(CarPlayNowPlayingButtons())
  }

  // MARK: - Selection

  /// `completion` is the car's: it is called exactly once, whatever becomes of the selection.
  /// With `asks`, a book that the listen offer would ask about asks instead of starting; the
  /// decision runs as the selection's own work, so a repeated tap joins it and another
  /// supersedes it.
  func select(
    _ selection: CarPlaySelection, asks: Bool = true, _ completion: @escaping () -> Void
  ) {
    endListenOffer()
    guard let graph else {
      completion()
      return
    }
    lastSelection = selection
    let decision = CarPlayListenOfferDecision()
    Task { [weak self, selections] in
      let outcome = await selections.select(selection) { [weak self] in
        if asks, let offer = await self?.offerToAsk(for: selection, graph: graph) {
          decision.offer = offer
          return .asked
        }
        return await graph.perform(selection)
      }
      completion()
      // An outcome for a graph or a scene that has gone is not this screen's to show.
      guard let self, self.isConnected, self.graph?.generation == graph.generation else {
        decision.offer?.cancel()
        return
      }
      if outcome == .asked, let offer = decision.offer {
        self.ask(offer, for: selection)
      } else {
        self.apply(CarPlayFeedback(outcome))
      }
    }
  }

  func selectChapter(_ row: CarPlayChapterRow) {
    guard let graph, let list = controls?.chapters else { return }
    if graph.selectChapter(row, list) == .accepted { show(.nowPlaying) }
  }

  private func cycleRate() {
    guard let graph, let next = controls?.nextRate else { return }
    // A refused write raises the phone's existing alert; the button redraws from the player.
    _ = graph.setRate(next)
  }

  private func apply(_ feedback: CarPlayFeedback) {
    switch feedback {
    case .none:
      break
    case .showNowPlaying:
      show(.nowPlaying)
    case .reload:
      rootKey = nil
      refresh()
    case .alert(let alert):
      present(alert)
    }
  }

  private func present(_ alert: CarPlayAlert) {
    var actions: [CPAlertAction] = []
    if alert.canRetry, let selection = lastSelection {
      actions.append(
        CPAlertAction(title: "Try Again", style: .default) { [weak self] _ in
          self?.dismissAlert()
          self?.select(selection) {}
        })
    }
    actions.append(CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.dismissAlert() })
    // A failure replaces an offer's alert rather than being dropped behind it.
    endListenOffer()
    presentReplacing(CPAlertTemplate(titleVariants: alert.titleVariants, actions: actions))
  }

  func dismissAlert() {
    guard alertIsShown else { return }
    alertIsShown = false
    interface.dismissAlert()
  }

  // MARK: - Navigation

  @discardableResult
  func show(_ screen: CarPlayScreen) -> Bool {
    guard isConnected, graph != nil, let steps = navigation.show(screen) else { return false }
    for step in steps {
      switch step {
      case .push(let screen): template(for: screen).map(interface.push)
      case .pop(let screen): template(for: screen).map(interface.pop(to:))
      }
    }
    releaseHiddenScreens()
    refresh()
    return true
  }

  private func template(for screen: CarPlayScreen) -> CPTemplate? {
    switch screen {
    case .root: return rootTemplate
    case .nowPlaying: return nowPlaying.template
    case .tab, .list, .upNext, .chapters:
      if let existing = screens[screen] { return existing.template }
      let created = Screen(title: smartListTitle(screen) ?? Self.title(for: screen))
      screens[screen] = created
      return created.template
    }
  }

  /// Drops the templates and reads of pushed lists that are no longer on the stack.
  private func releaseHiddenScreens() {
    let tabsAreRoot = rootTemplate is CPTabBarTemplate
    for screen in screens.keys where navigation.stack.contains(screen) == false {
      switch screen {
      case .root, .nowPlaying:
        continue
      case .tab:
        if tabsAreRoot { continue }
      case .list(.smartList(let id)):
        graph?.closeSmartList(id)
      case .list(let route):
        pagedLists.removeValue(forKey: route)?.cancel()
      case .upNext, .chapters:
        break
      }
      screens[screen] = nil
    }
  }

  // MARK: - Thumbnails

  /// Only the list on screen asks for artwork; rows are already drawn with their text.
  private func requestArtwork(_ limits: CarPlayLimits) {
    guard let artwork, let graph else { return }
    var visible = navigation.top
    if visible == .root, rootTemplate is CPTabBarTemplate { visible = .tab(selectedTab) }
    guard let screen = screens[visible] else {
      artwork.show([]) { _, _ in }
      return
    }
    func key(_ row: CarPlayBrowseRow) -> CarPlayArtworkKey {
      CarPlayArtworkKey(
        generation: graph.generation, reference: row.artwork, pixelSize: limits.imagePixelSize,
        isDark: limits.isDark)
    }
    let rows = screen.rows.values.filter { screen.imaged.contains($0.id) == false }
    let held = artwork.show(rows.map(key)) { [weak self, weak screen] loaded, image in
      guard let self, let screen, self.screens[visible] === screen else { return }
      for row in screen.rows.values where key(row) == loaded { self.setImage(image, row.id, on: screen) }
    }
    for row in rows { held[key(row)].map { setImage($0, row.id, on: screen) } }
  }

  private func setImage(_ image: UIImage, _ rowID: String, on screen: Screen) {
    guard screen.imaged.insert(rowID).inserted else { return }
    screen.items[rowID]?.setImage(image)
  }

  private static func title(for screen: CarPlayScreen) -> String {
    switch screen {
    case .root, .nowPlaying: "Whirr"
    case .tab(let tab): tab.title
    case .list(.audiobooks): "All Books"
    case .list(.authors): "Authors"
    case .list(.series): "Series"
    case .list(.authorBooks(let name)), .list(.seriesBooks(let name)): name
    case .list(.latestEpisodes): "New Episodes"
    case .list(.showEpisodes): "Episodes"
    case .list(.downloads): "Downloads"
    case .list(.podcastShows): "Podcasts"
    case .list(.recentBooks): "Recently Added"
    case .list(.continueListening): "Continue"
    case .list(.upNext), .upNext: "Up Next"
    case .list(.smartList): "Smart List"
    case .chapters: "Chapters"
    }
  }

  private static func symbol(for tab: CarPlayTab) -> String {
    switch tab {
    case .continueListening: "play.circle"
    case .books: "book"
    case .podcasts: "antenna.radiowaves.left.and.right"
    case .downloads: "arrow.down.circle"
    }
  }
}
