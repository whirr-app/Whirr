import ABSApi
import AppModel
import Foundation
import Observation
import Persistence

/// The podcasts-only shell's tab bar, as data: the shell builds it from this table, and the tests
/// pin its titles, symbols and sections. Home is the `.podcasts` section deliberately; the mode
/// mints no section for it, and Library is the `.shows` section (`Section.library` stays the
/// connected Library). Up Next is the queue as a tab, which the connected set keeps as a sheet.
/// Search is not in the table: it is drawn beside it with the search role,
/// which the table's `ForEach` cannot carry.
enum PodcastsOnlyShellPresentation {
  struct Tab: Equatable, Sendable {
    let title: String
    let systemImage: String
    let section: NavigationModel.Section
    /// The navigation title the screen inside the tab supplies, or nil where the screen names
    /// itself.
    let navigationTitle: String?
  }

  /// The navigation title the table gives a tab's screen; the views read it here so the table is
  /// the single source.
  static func title(for section: NavigationModel.Section) -> String {
    tabs.first { $0.section == section }?.navigationTitle ?? ""
  }

  static let tabs: [Tab] = [
    Tab(
      title: "Home", systemImage: "house", section: .podcasts,
      navigationTitle: "Home"),
    Tab(
      title: "Library", systemImage: "books.vertical", section: .shows,
      navigationTitle: "Library"),
    Tab(
      title: ListeningQueueSheetPresentation.title,
      systemImage: ListeningQueueSheetPresentation.upNextSymbol, section: .upNext,
      navigationTitle: ListeningQueueSheetPresentation.title),
  ]

  /// The Search tab, drawn outside `tabs` with `role: .search`.
  static let searchTitle = "Search"
  static let searchSystemImage = "magnifyingglass"
}

/// The shell-level editorial work gate: a pure level calculation over the current presentation
/// bindings. Any active presentation suspends work; release waits for that presentation's
/// `onDismiss`, after its dismissal animation completes.
enum EditorialSuspensionPolicy {
  static func suspended(
    settingsPresented: Bool,
    episodePresented: Bool,
    itemDetailPresented: Bool,
    playerPresented: Bool
  ) -> Bool {
    settingsPresented || episodePresented || itemDetailPresented || playerPresented
  }
}

enum LibraryShellPresentation {
  static let settingsSystemImage = "gearshape"

  /// ADR 0008: item detail is pushed at compact width and raised as a centred card at regular
  /// width. The shell resolves its window's size class and hands the answer to `NavigationModel`,
  /// which cannot read one. That keeps `navigate(to: .itemDetail)` the single call-site vocabulary.
  static func itemDetailPresentation(
    isRegularWidth: Bool
  ) -> NavigationModel.ItemDetailPresentation {
    isRegularWidth ? .card : .push
  }

  /// Item selection defers navigation two ways: podcasts only yield once so the search field's
  /// focus resignation can commit, while books wait out the palette-preparation budget.
  enum SelectionNavigationScheduling: Equatable {
    case afterCurrentTransaction
    case afterPalettePreparation
  }

  static func selectionNavigationScheduling(
    for category: ItemMediaCategory
  ) -> SelectionNavigationScheduling {
    switch category {
    case .podcast:
      return .afterCurrentTransaction
    case .audiobook, .ebook:
      return .afterPalettePreparation
    }
  }

  /// `CaseIterable` in the order `rootToolbar` declares its items: inboard to outboard, Select,
  /// funnel, Add Podcast, Shows' Arrange menu, the connected Podcasts root's Layout menu, then the
  /// gear. Select is inboard of the filter and the gear keeps the outside edge. Every section's `rootToolbarTrailingOrder` must be a
  /// subsequence of this (see `toolbarOrdersAreExpressibleByTheShell`).
  enum RootToolbarTrailingItem: Equatable, Hashable, CaseIterable {
    case select
    case filter
    case addFeed
    /// The podcasts-only Shows tab's Arrange menu (layout, sort and Edit Order), which gives way
    /// to Done while reordering. Driven by `NativePodcastShowsModel`; the pushed all-shows page
    /// still declares its own.
    case arrange
    /// The connected Podcasts root's Layout menu: the layout its Your Shows preview and the
    /// pushed Your Shows page share, and the Episode Badges switch.
    case layout
    case settings
  }

  /// Decides what the trailing group holds and in what order. `rootToolbar` builds straight from
  /// this, so no section declares its own controls separately.
  ///
  /// The funnel is always inboard of the gear: Settings is the one control every section shares,
  /// so it holds the outside edge and the per-section control sits beside it.
  ///
  /// The mode's Library tab (`.shows`) carries an order only in the podcasts-only set. The connected
  /// set redirects it to a screen it already draws, so it never asks the shell for its toolbar.
  static func rootToolbarTrailingOrder(
    in section: NavigationModel.Section,
    tabSet: NavigationModel.TabSet,
    nativeSubscriptionsEnabled: Bool,
    isSelecting: Bool
  ) -> [RootToolbarTrailingItem] {
    guard !isSelecting, showsSettingsShortcut(in: section) else { return [] }
    switch section {
    case .library: return [.select, .filter, .settings]
    // The mode's Search has no filters; the connected one's funnel drives `SearchModel`.
    case .search: return tabSet == .podcastsOnly ? [.settings] : [.filter, .settings]
    // Add Podcast is a per-section control, so it is placed here rather than from inside
    // `PodcastsView`. Inboard of the gear, as above.
    // The mode's Home is this section too; its layout lives on its Library tab.
    case .podcasts:
      let layout: [RootToolbarTrailingItem] = tabSet == .connected ? [.layout] : []
      return (nativeSubscriptionsEnabled ? [.addFeed] : []) + layout + [.settings]
    case .shows:
      return tabSet == .podcastsOnly ? [.addFeed, .arrange, .settings] : []
    // Neither set draws Downloads as a tab: both redirect it, so it is never the current section.
    case .downloads: return []
    // The queue's ⋯ is the screen's own item, inboard of this gear.
    case .home, .upNext, .settings: return [.settings]
    }
  }

  /// Whether a root keeps its title at large size in the bar rather than as a collapsing large
  /// title. The collapse relays out the whole navigation bar each time a fling crosses the top of
  /// the page; on device that layout preceded every Podcasts scroll hitch, and a shorter page
  /// crosses the top more often. Library matches so the three shelf roots sit at one level.
  /// Search shows no title at all (`hidesRootTitle`), in the mode as in the connected set. The mode's Library tab is a shelf root too.
  static func usesInlineLargeTitle(in section: NavigationModel.Section) -> Bool {
    switch section {
    case .home, .library, .podcasts, .shows, .downloads, .upNext: true
    case .search, .settings: false
    }
  }

  /// Whether a root shows no title in its bar. Tapping the Search tab activates its field, and an
  /// active search hides the bar's title, so a title there would flash for a frame or two on every
  /// visit. The field and the selected tab already name the screen.
  static func hidesRootTitle(in section: NavigationModel.Section) -> Bool {
    section == .search
  }

  /// Whether the shell-wide status glyphs (connectivity, sign-in, downloads) lead the bar. The
  /// Settings sheet shares the shell's toolbar but leads with its close button, which a glyph would
  /// push inwards; the tab it was opened from still shows them.
  static func showsShellStatus(in section: NavigationModel.Section) -> Bool {
    section != .settings
  }

  /// Whether Library's Select control is present: only Titles offers selection. Derived from the
  /// shell's browse mode so it is right on the first frame of a pop back; a flag set from
  /// appearance callbacks would drop the control for the whole swipe.
  static func showsSelectionEntry(in mode: LibraryBrowsePresentation.Mode) -> Bool {
    mode == .titles
  }

  /// SwiftUI receives four structurally similar `NavigationStack`s from the shared section
  /// builder. Each gets the same durable identity as its tab so an outgoing stack is never reused
  /// as the incoming tab for a frame while the system coordinates the tab transition.
  static func navigationStackIdentity(
    for section: NavigationModel.Section
  ) -> NavigationModel.Section {
    section
  }

  /// Settings is raised from a content root's toolbar, so the shortcut appears on every section
  /// except the one it opens. The settings stack is built through the same `section(_:)` helper
  /// and must not offer a gear that reopens what you are already inside.
  static func showsSettingsShortcut(in section: NavigationModel.Section) -> Bool {
    section != .settings
  }

  /// Selection knows the destination's full artwork identity before SwiftUI mounts it. Building
  /// the key here keeps the tap-time request identical to `ItemDetailView`'s hero request, so both
  /// subscribers join one pipeline operation rather than loading two variants.
  static func detailArtworkPreflightKey(
    for route: NavigationModel.Route,
    source: ArtworkSource?,
    displayScale: CGFloat
  ) -> ArtworkKey? {
    switch route {
    case .itemDetail(let itemID, let seed):
      guard itemID.isEmpty == false, let source else { return nil }
      // The seed is the tapped row, so it carries the revision the hero keys by. A seedless route
      // (a deep link) has none; its preflight is unversioned and the hero re-keys once the item
      // loads.
      return ArtworkKey(
        source: source,
        itemID: itemID,
        variant: DetailArtwork.variant(
          itemID: itemID, revision: seed?.artworkRevision ?? .unversioned,
          displayScale: Double(displayScale)),
        revision: seed?.artworkRevision ?? .unversioned)

    case .podcastShow(let itemID, _, let seed):
      // A seedless route has no provider identity yet; guessing an account-scoped key would
      // preflight the wrong namespace for an RSS show.
      guard itemID.isEmpty == false, seed != nil, let source else { return nil }
      return ArtworkKey(
        source: source,
        itemID: itemID,
        variant: .homeCard(
          displaySize: Double(HomeView.cardCoverSize), displayScale: Double(displayScale)),
        revision: seed?.artworkRevision ?? .unversioned)

    default:
      return nil
    }
  }
}

/// A monotonic counter, so repeated taps (same section value) still register as changes. Library
/// alone needs it: its `.searchable` drawer sits above where the system's reselect scroll stops,
/// while Home and Podcasts keep their filter row at offset zero and a second scroll would race.
struct LibraryReselectRequests: Equatable {
  private(set) var count = 0

  /// Separate from `record` so the caller can skip the `mutating` call entirely. Calling a
  /// mutating method on `@State` writes the box back whether or not the value changed, and that
  /// write invalidates the shell on every tab switch, not just a Library reselect.
  static func isReselect(
    _ selection: NavigationModel.Section,
    current: NavigationModel.Section
  ) -> Bool {
    selection == .library && selection == current
  }

  mutating func record(
    _ selection: NavigationModel.Section,
    current: NavigationModel.Section
  ) {
    guard Self.isReselect(selection, current: current) else { return }
    count += 1
  }
}

/// The `TabView`'s selection, reached through a key path on one long-lived object.
///
/// A `Binding(get:set:)` built in the shell's body is a new location each evaluation, re-evaluating
/// `TabView` and every visited tab; `Bindable(relay).selection` is stable. The closures are
/// refreshed per body evaluation and not observed.
@MainActor
@Observable
final class LibraryTabSelectionRelay {
  @ObservationIgnored var read: () -> NavigationModel.Section = { .home }
  @ObservationIgnored var write: (NavigationModel.Section) -> Void = { _ in }

  var selection: NavigationModel.Section {
    get { read() }
    set { write(newValue) }
  }
}

/// Shell-owned subscriber for the exact detail artwork operation. Separate from the bounded
/// palette/navigation task so starting a transfer never extends navigation's one-frame palette
/// budget. Replacing a selection cancels this subscriber only;
/// `ArtworkImagePipeline` keeps shared work alive when the mounted destination is still waiting.
@MainActor
final class LibrarySelectionArtworkPreflight {
  private var task: Task<Void, Never>?
  private var itemID: String?

  func start(
    key: ArtworkKey?,
    operation: @escaping @Sendable (ArtworkKey) async -> Void
  ) {
    task?.cancel()
    task = nil
    itemID = key?.itemID
    guard let key else { return }
    task = Task(priority: .userInitiated) {
      await operation(key)
    }
  }

  /// Cancels the preflight when the destination goes away, so the pipeline's pre-decode checkpoint
  /// fires instead of finishing for nobody. Matched on item: a push from a detail screen
  /// disappears the covered one, which is not the new destination going away.
  func destinationDisappeared(itemID: String) {
    guard self.itemID == itemID else { return }
    task?.cancel()
    task = nil
    self.itemID = nil
  }
}

/// Pure get/set pair behind `LibraryShellView`'s settings `.sheet(isPresented:)` binding, as
/// `PlayerPresentationBinding` is for the expanded player. `NavigationModel`'s presentation is
/// `private(set)`, so this forms the `Binding<Bool>`; a plain struct lets both directions be
/// asserted without constructing a view.
@MainActor
struct SettingsPresentationBinding {
  let navigation: NavigationModel

  var get: Bool { navigation.settingsPresentation == .presented }

  func set(_ isPresented: Bool) {
    if isPresented {
      navigation.presentSettings()
    } else {
      // Also the path a system swipe-down dismissal takes, indistinguishable from Done here.
      navigation.dismissSettings()
    }
  }
}
