import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

extension PodcastShowViewPresentation {
  static func notFoundMessage(for itemID: String) -> String {
    if PodcastSourceIdentity(itemId: itemID)?.rssFeedId != nil {
      return "This podcast is not subscribed on this device."
    }
    return "This podcast is no longer in your synced library."
  }
}

struct PodcastShowView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @State private var deferredShow = DeferredModel<PodcastShowModel>()
  @State private var deferredItem = DeferredModel<ItemDetailModel>()
  @State var homeWashProvider: HomeWashProvider
  @Environment(\.episodeArchive) var archive
  @State var editMode: EditMode = .inactive
  @State var selection = BatchSelectionController<String, MediaItemAction>()
  @State var isSelectingForShowSave = false
  @State var isShowingSelectionFailure = false
  @State var selectionConfirmationMessage = ""
  @State var downloadRemovalMessage: String?
  /// Set while the state glyph's explanation is up. The glyph says "something is off"; the
  /// sentence behind it says what.
  @State var isShowingStateExplanation = false
  @State private var backdrop = PodcastShowBackdropState()
  /// Whether the header's title is on screen. Read by the bar title: it
  /// flips mid scroll, and a `@State Bool` here would rebuild the whole list at each crossing.
  @State private var barTitleState = PodcastShowBarTitleState()
  /// False for a beat after the page appears, so the first load's Continue card does not slide the
  /// list. See `PodcastShowViewPresentation.continueSlotAnimation`.
  @State private var isContinueSlotSettled = false
  /// Whether the toolbar magnifier has revealed the episode search field. Changes only on a tap or
  /// a blur, so the list rebuild it costs is one per gesture.
  @State var isEpisodeSearchRevealed = false
  @State var isConfirmingUnsubscribe = false
  @State var serverRemovalConfirmation: NativeEpisodeServerSaveRemovalConfirmation?
  /// Whichever row's failed-download control was tapped last; one alert host for the whole list.
  @State var downloadFailureAlert: PodcastDownloadFailurePresentation.Alert?
  @Environment(\.dismiss) var dismiss
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  let itemID: String
  let seed: ItemSummary?
  let library: any LibraryReading
  let nativePodcastShowsReading: any NativePodcastShowsReading
  let coverClient: any ArtworkServing
  let paletteService: CoverPaletteService
  let followedShowArtworkSources: FollowedShowArtworkSources?
  /// Read once for the whole list, never per row. The availability policy only needs the player's
  /// deduplicated Now Playing identity.
  let playback: PlaybackModel
  let makeModel: () -> PodcastShowModel
  let onSearch: (String) -> Void
  /// The row's tap presents the episode card rather than playing. See `PodcastShowContentView`
  /// for the row's `onSelect` callback.
  let onPresentEpisode: (NavigationModel.PodcastEpisodeRef) -> Void
  /// The overflow's "Show Settings" row. `LibraryShellView` installs
  /// `PodcastShowViewPresentation.showSettingsDestination(itemID:)` through
  /// `NavigationModel.navigate(to:)`, as every other Settings entry point does.
  let onOpenShowSettings: (String?) -> Void
  var refreshOnAppear = true

  @Environment(\.displayScale) var displayScale

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var paneWidth: CGFloat = 0

  var columnWidth: CGFloat? {
    PodcastShowViewPresentation.infoColumnWidth(
      width: paneWidth, regular: horizontalSizeClass == .regular && verticalSizeClass == .regular,
      typeSize: dynamicTypeSize)
  }

  private var coverSize: CGFloat {
    PodcastsViewPresentation.headerArtworkSize(
      horizontalSizeClass: horizontalSizeClass,
      verticalSizeClass: verticalSizeClass,
      isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
  }

  /// Artwork and wash share one request per size-class pair, independent of the drawn frame and
  /// of the accessibility size, so only crossing between the compact and regular header refetches.
  var artworkDisplaySize: CGFloat {
    PodcastsViewPresentation.headerArtworkRequestSize(
      horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
  }

  init(
    itemID: String,
    seed: ItemSummary? = nil,
    library: any LibraryReading,
    nativePodcastShowsReading: any NativePodcastShowsReading,
    coverClient: any ArtworkServing,
    paletteService: CoverPaletteService,
    followedShowArtworkSources: FollowedShowArtworkSources? = nil,
    playback: PlaybackModel,
    makeModel: @escaping () -> PodcastShowModel,
    onSearch: @escaping (String) -> Void,
    onPresentEpisode: @escaping (NavigationModel.PodcastEpisodeRef) -> Void,
    onOpenShowSettings: @escaping (String?) -> Void,
    refreshOnAppear: Bool = true
  ) {
    self.itemID = itemID
    self.seed = seed
    self.library = library
    self.nativePodcastShowsReading = nativePodcastShowsReading
    self.coverClient = coverClient
    self.paletteService = paletteService
    self.followedShowArtworkSources = followedShowArtworkSources
    self.playback = playback
    self.makeModel = makeModel
    self.onSearch = onSearch
    self.onPresentEpisode = onPresentEpisode
    self.onOpenShowSettings = onOpenShowSettings
    self.refreshOnAppear = refreshOnAppear
    _homeWashProvider = State(
      initialValue: HomeWashProvider(
        service: paletteService,
        // The environment is not readable here. The compact request is the shared card variant;
        // each `request` below passes the size-class request, which replaces it.
        displaySize: PodcastsViewPresentation.headerArtworkRequestSize(
          horizontalSizeClass: .compact, verticalSizeClass: nil),
        displayScale: 1, artworkRole: .homeCard))
  }

  var model: PodcastShowModel {
    deferredShow.resolve(makeModel)
  }

  private var itemModel: ItemDetailModel {
    deferredItem.resolve {
      ItemDetailModel(
        itemId: itemID, seed: seed, library: library,
        nativePodcastShowsReading: nativePodcastShowsReading)
    }
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PodcastShowView")
    #endif
    pageFeedbackAndTasks(serverSaveSheets(pageSelectionAlerts(pageSelection)))
      .libraryOpenMilestones(
        .show(itemID), isTitled: loadedItem != nil || seed != nil, isPopulated: !model.episodes.isEmpty)
  }

  /// The selection chrome and the two selection resets, before any alert or task.
  private var pageSelection: some View {
    content
      .disabled(selection.isPerforming)
      .selectionChrome(
        isSelecting: editMode.isEditing,
        selectionTitle: selectionTitle,
        title: columnWidth == nil
          ? PodcastShowViewPresentation.navigationTitle(
            showTitle: (loadedItem ?? seed)?.title) : "",
        titleDisplayMode: .inline
      )
      .toolbar { screenToolbar }
      .toolbar { barTitle }
      .toolbar(editMode.isEditing ? .hidden : .automatic, for: .tabBar)
      .hidesPlayerAccessory(whileSelecting: editMode.isEditing)
      .environment(\.editMode, $editMode)
      .navigationBarBackButtonHidden(editMode.isEditing)
      .onChange(of: editMode) { _, mode in
        if !mode.isEditing {
          selection.selected.removeAll()
          model.serverSave.disarmShowSave()
          isSelectingForShowSave = false
        }
      }
      .onChange(of: visibleEpisodeIDs) { _, ids in
        selection.selected.formIntersection(ids)
      }
  }

  struct PageWashTaskKey: Hashable {
    let itemID: String
    let source: ArtworkSource?
    let revision: ArtworkRevision
  }

  /// The loaded show, else the row that was tapped: both carry the revision every other surface
  /// keys this show's cover by.
  private var pageArtworkRevision: ArtworkRevision {
    (loadedItem ?? seed)?.artworkRevision ?? .unversioned
  }

  var pageWashSubject: EditorialWashSubject {
    EditorialWashSubject(
      itemID: PodcastShowViewPresentation.washKey(for: itemID),
      artworkSource: resolvedPageArtworkSource, artworkRevision: pageArtworkRevision)
  }

  var loadedItem: ItemSummary? {
    guard case .loaded(let item) = itemModel.state else { return nil }
    return item
  }

  private var resolvedPageArtworkSource: ArtworkSource? {
    PodcastShowViewPresentation.pageArtworkSource(
      seed: seed,
      resolverSource: followedShowArtworkSources?.source(for: itemID),
      loadedItem: loadedItem)
  }

  var pageWashTaskKey: PageWashTaskKey {
    PageWashTaskKey(
      itemID: itemID, source: resolvedPageArtworkSource, revision: pageArtworkRevision)
  }

  private var content: some View {
    let placeholder = PodcastShowViewPresentation.screenPlaceholder(for: itemModel.state)

    return
      HStack(alignment: .top, spacing: WhirrSpacing.medium) {
        if let columnWidth, let item = loadedItem {
          showInformation(item, width: columnWidth)
        }
        episodeList
          .frame(maxWidth: horizontalSizeClass == .regular ? PodcastsViewPresentation.episodeReadingMeasure : .infinity)
      }
      .frame(maxWidth: .infinity)
      .background(pageBackground)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        paneWidth = $0
      }
      // An overlay, not content: the screen placeholder must never add height to the scroll host.
      .overlay {
        if let placeholder {
          screenPlaceholderView(placeholder)
            .allowsHitTesting(placeholder.allowsHitTesting)
        }
      }
      .refreshable { await model.refresh() }
  }

  /// The list itself: the header and rows. The reader brings a newly revealed search field into
  /// view: revealed from far down the list, its row would otherwise appear off screen.
  private var episodeList: some View {
    ScrollViewReader { proxy in
      list
        .onChange(of: isEpisodeSearchRevealed) { _, isRevealed in
          guard isRevealed else { return }
          withAnimation(StateMotion.modeChange(reduceMotion: reduceMotion)) {
            proxy.scrollTo(PodcastAccessibilityID.episodeSearchField, anchor: .top)
          }
        }
    }
  }

  private var list: some View {
    // A nil binding in browsing mode preserves the row's ordinary long-press context menu.
    List(selection: editMode.isEditing ? $selection.selected : nil) {
      if case .loaded(let item) = itemModel.state {
        if columnWidth != nil {
          HStack {
            Text("Episodes").font(.title.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            if let order = model.sortOrder {
              sortPicker(selected: order)
                .labelsHidden()
                .accessibilityLabel(PodcastShowViewPresentation.sortPickerTitle)
                .tint(showPalette.pageText)
            }
          }
          .padding(.vertical, WhirrSpacing.small)
          .listRowInsets(
            EdgeInsets(top: 0, leading: WhirrSpacing.medium, bottom: 0, trailing: WhirrSpacing.medium)
          )
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
          .selectionDisabled()
        }
        PodcastShowContentView(
          showsHeader: columnWidth == nil,
          model: model,
          item: item,
          palette: showPalette,
          itemID: itemID,
          coverClient: coverClient,
          playback: playback,
          artworkDisplaySize: artworkDisplaySize,
          coverSize: coverSize,
          backdrop: backdrop,
          onSearch: onSearch,
          onPresentEpisode: onPresentEpisode,
          onOpenShowSettings: onOpenShowSettings,
          onRequestUnsubscribe: { isConfirmingUnsubscribe = true },
          onDownloadFailure: { status, episodeID, isAvailableOnServer in
            downloadFailureAlert = PodcastDownloadFailurePresentation.alert(
              for: status, episodeID: episodeID, isAvailableOnServer: isAvailableOnServer)
          },
          onRequestServerRemoval: { serverRemovalConfirmation = .init(episodeID: $0) },
          onHeaderTitleVisibilityChange: { barTitleState.setHeaderTitleVisible($0) },
          isSearchRevealed: isEpisodeSearchRevealed,
          onSearchBlur: {
            if model.episodeQuery.isEmpty { isEpisodeSearchRevealed = false }
          }
        )
        .onAppear {
          homeWashProvider.request(
            [item.washSubject], intent: .visible,
            displaySize: artworkDisplaySize, displayScale: displayScale, artworkRole: .homeCard)
        }
      }
    }
    // A ForEach forwards this identifier to its rows and their controls. Keep it on the
    // collection itself so automation can address the list without replacing row identities.
    .accessibilityIdentifier(PodcastAccessibilityID.episodeList)
    .listStyle(.plain)
    // The header's spacer and synopsis continuation rows are shorter than the default minimum.
    .environment(\.defaultMinListRowHeight, 0)
    .scrollDismissesKeyboard(.interactively)
    .scrollContentBackground(.hidden)
    // Completion is observed on the List so the list can remain scrollable during the batch;
    // attaching this to the long outer modifier chain can exceed SwiftUI's type-checker limit.
    .onChange(of: model.serverSave.batchServerSaveCompletionVersion) { _, _ in
      selection.selected.removeAll()
      withAnimation(StateMotion.modeChange(reduceMotion: reduceMotion)) { editMode = .inactive }
    }
    .primaryScrollEdgeEffect(isSelecting: editMode.isEditing)
    .selectionMarkTint(isSelecting: editMode.isEditing)
    .modifier(
      ContinueSlotMotion(
        model: model, playback: playback, itemID: itemID, isSettled: isContinueSlotSettled,
        reduceMotion: reduceMotion)
    )
    .task(id: itemID) {
      isContinueSlotSettled = false
      try? await Task.sleep(for: PodcastShowViewPresentation.continueSlotSettleDelay)
      isContinueSlotSettled = !Task.isCancelled
    }
  }

  /// Resolved once per body pass and read by both the page background and the content. A miss
  /// (no record yet, or a cover too grey to yield one) is the neutral wash, whose palette paints
  /// no region, so the uncoloured page is an ordinary path.
  var showPalette: PodcastShowViewPresentation.ShowPalette {
    let wash = homeWashProvider.wash(for: pageWashSubject)
    return PodcastShowViewPresentation.palette(for: wash)
  }

  private var pageBackground: some View {
    let wash = showPalette.headerWash
    return WhirrColorToken.editorialBackground.color
      .overlay {
        if let wash {
          wash.pageColor.opacity(columnWidth == nil ? 1 : 0.25)
        }
      }
      .overlay(alignment: .top) { PodcastShowBackdrop(state: backdrop, wash: wash) }
      .ignoresSafeArea()
  }

  @ViewBuilder
  private func screenPlaceholderView(
    _ placeholder: PodcastShowViewPresentation.ScreenPlaceholder
  ) -> some View {
    switch placeholder {
    case .loading:
      DelayedLoadingView(message: "Loading podcast…")
    case .notFound:
      EmptyStateView(
        title: "Podcast Not Found",
        message: PodcastShowViewPresentation.notFoundMessage(for: itemID),
        systemImage: "questionmark.folder")
    }
  }

  /// What the bar shows, as opposed to `navigationTitle`, which the back button and its history
  /// menu read and so names the show throughout. Always present outside selection, with only its
  /// opacity following the header, so the bar never re-lays-out as the header crosses it and has
  /// nothing to clip while the toolbar group morphs during the push.
  @ToolbarContentBuilder private var barTitle: some ToolbarContent {
    if !editMode.isEditing, columnWidth == nil {
      ToolbarItem(placement: .principal) {
        PodcastShowBarTitle(
          title: PodcastShowViewPresentation.navigationTitle(
            showTitle: (loadedItem ?? seed)?.title),
          screenPlaceholder: PodcastShowViewPresentation.screenPlaceholder(for: itemModel.state),
          state: barTitleState)
      }
    }
  }

  var stateIndicator: PodcastShowViewPresentation.StateIndicator? {
    PodcastShowViewPresentation.stateIndicator(for: model.state)
  }

  /// Sits beside the options menu rather than in the list: a toolbar item can come and go without
  /// moving any episode row. The glyph carries the fact; a tap carries the sentence.
  func stateIndicatorButton(
    _ indicator: PodcastShowViewPresentation.StateIndicator
  ) -> some View {
    Button {
      isShowingStateExplanation = true
    } label: {
      Image(systemName: indicator.systemImage)
    }
    .accessibilityLabel(indicator.title)
    .accessibilityHint(indicator.message)
    .accessibilityIdentifier(PodcastAccessibilityID.showStateIndicator)
  }

  func perform(showMenuItem item: PodcastShowViewPresentation.ShowMenuItem) {
    switch PodcastShowMenuAction(rawValue: item.id) {
    case .removeAllDownloads:
      downloadRemovalMessage = PodcastShowViewPresentation.removeAllConfirmation(
        count: model.episodesToRemove().count)
    case .openSettings:
      let title: String? = if case .loaded(let item) = itemModel.state { item.title } else { nil }
      onOpenShowSettings(title)
    case .saveShow:
      beginShowSaveSelection()
    case .unsubscribe:
      isConfirmingUnsubscribe = true
    case .shareShow, nil:
      // Share Show is a `ShareLink`, which presents the sheet itself.
      break
    }
  }
}

/// Whether the header's title is on screen, held outside `PodcastShowView`'s own state.
///
/// A value in `@State` would rebuild the screen's `body` (here, a whole `List`) each time it
/// changes mid-scroll. Observation is per-property, so putting the value behind a reference and
/// reading it only in the bar title keeps the list out of the update.
/// Starts true: the header draws on the first frame, so the bar stays empty through the push.
@Observable final class PodcastShowBarTitleState {
  private(set) var isHeaderTitleVisible = true

  /// Ignores an unchanged value, so a repeated report notifies no one.
  func setHeaderTitleVisible(_ isVisible: Bool) {
    guard isVisible != isHeaderTitleVisible else { return }
    isHeaderTitleVisible = isVisible
  }
}

/// The show's name in the bar, faded by opacity alone so the bar never re-lays-out.
private struct PodcastShowBarTitle: View {
  let title: String
  let screenPlaceholder: PodcastShowViewPresentation.ScreenPlaceholder?
  let state: PodcastShowBarTitleState

  var body: some View {
    let isShown = PodcastShowViewPresentation.showsBarTitle(
      screenPlaceholder: screenPlaceholder, isHeaderTitleVisible: state.isHeaderTitleVisible)
    Text(title)
      .font(.headline)
      .lineLimit(1)
      .opacity(isShown ? 1 : 0)
      .animation(.easeInOut(duration: 0.2), value: isShown)
      .accessibilityHidden(!isShown)
  }
}

/// Slides the list when playback moves the Continue card in or out. A modifier of its own so the
/// episodes and playback reads it observes invalidate only this, not the whole page's body.
private struct ContinueSlotMotion: ViewModifier {
  let model: PodcastShowModel
  let playback: PlaybackModel
  let itemID: String
  let isSettled: Bool
  let reduceMotion: Bool

  func body(content: Content) -> some View {
    content.animation(
      PodcastShowViewPresentation.continueSlotAnimation(
        isSettled: isSettled, reduceMotion: reduceMotion),
      value: PodcastShowViewPresentation.continueSlotMotionKey(
        observedID: model.continueEpisodeID, episodes: model.episodes, itemID: itemID,
        loaded: playback.nowPlayingIdentity,
        isStartingOrPlaying: playback.isStartingOrPlayingEpisode(for: itemID))
    )
  }
}
