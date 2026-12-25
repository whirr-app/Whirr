import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The all-shows page: the complete, ordered server-show grid the Podcasts root's bounded
/// six-show preview pushes to. Shares one `PodcastShowsModel` with the root (`RootComposition`).
/// The grid and reordering are `AllShowsGrid`'s; this screen owns the toolbar, sort menu, alerts,
/// refresh and editing-session lifecycle.
struct PodcastShowsView<Header: View>: View {
  @Bindable var model: PodcastShowsModel
  let coverClient: any ArtworkServing
  let paletteService: CoverPaletteService
  let playback: PlaybackModel
  let actions: ItemActionsModel
  let onSelectShow: (ItemSummary) -> Void
  let onSearch: (String) -> Void
  /// The combined all-shows host asks the active child to finish its normal Done path before a
  /// source switch. Nil keeps this view source-compatible for focused previews/tests.
  let sourceSwitchGate: PodcastShowsSourceSwitchGate?
  /// The layout choice, where the screen offers one. Nil draws `.standard` with no Layout row.
  let layout: PodcastShowGridDensityStore?
  /// Recent-release counts for the covers, observed by the host. Nil draws no badges.
  let episodeBadges: PodcastEpisodeBadgeCounts?
  /// The Arrange menu's switch. Nil omits it.
  let episodeBadgePreference: PodcastEpisodeBadgePreference?
  /// The host's source picker, rendered as this scroll view's first row rather than above it.
  /// See `PodcastShowsHostView` for why the navigation bar needs it to be scroll content.
  let header: Header

  @State private var session = PodcastShowsEditingSession()
  @State private var resetConfirmation = PodcastShowsResetConfirmation()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    model: PodcastShowsModel,
    coverClient: any ArtworkServing,
    paletteService: CoverPaletteService,
    playback: PlaybackModel,
    actions: ItemActionsModel,
    onSelectShow: @escaping (ItemSummary) -> Void,
    onSearch: @escaping (String) -> Void,
    sourceSwitchGate: PodcastShowsSourceSwitchGate? = nil,
    layout: PodcastShowGridDensityStore? = nil,
    episodeBadges: PodcastEpisodeBadgeCounts? = nil,
    episodeBadgePreference: PodcastEpisodeBadgePreference? = nil,
    @ViewBuilder header: () -> Header
  ) {
    _model = Bindable(model)
    self.coverClient = coverClient
    self.paletteService = paletteService
    self.playback = playback
    self.actions = actions
    self.onSelectShow = onSelectShow
    self.onSearch = onSearch
    self.sourceSwitchGate = sourceSwitchGate
    self.layout = layout
    self.episodeBadges = episodeBadges
    self.episodeBadgePreference = episodeBadgePreference
    self.header = header()
  }

  private var shows: [ItemSummary] { PodcastShowsViewPresentation.shows(in: model.state) }
  private var modelOrder: [String] { shows.map(\.serverItemId) }

  var body: some View {
    content
      .itemActionErrorAlert(actions)
      .refreshable { await model.refresh() }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          if PodcastShowsViewPresentation.arrangeMenuIsAvailable(isEditing: session.isEditing) {
            arrangeMenu
          } else {
            Button(PodcastShowsViewPresentation.doneButtonTitle) { setEditing(false) }
          }
        }
      }
      .onAppear {
        session.observe(order: modelOrder)
        sourceSwitchGate?.register(source: .server, prepare: prepareForSourceSwitch)
      }
      .onDisappear { sourceSwitchGate?.unregister(source: .server) }
      .onChange(of: modelOrder) { _, order in session.observe(order: order) }
      .onChange(of: model.isEditingAllowed) { _, allowed in
        session.syncGate(isEditingAllowed: allowed, order: modelOrder)
      }
      // One alert at screen scope, not one per tile.
      .alert(
        PodcastShowsViewPresentation.navigationTitle,
        isPresented: Binding(
          get: { model.actionErrorMessage != nil },
          set: { if $0 == false { model.dismissActionError() } })
      ) {
        Button("OK", role: .cancel) { model.dismissActionError() }
      } message: {
        Text(model.actionErrorMessage ?? "")
      }
      // Only choosing Alphabetical under Custom presents this, and only its confirm button calls
      // the model, so the order cannot be lost by accident. The menu has collapsed by then, so
      // the confirmation needs a stable, centred alert host.
      .alert(
        PodcastShowsViewPresentation.resetConfirmationTitle,
        isPresented: Binding(
          get: { resetConfirmation.isPresented },
          set: { if $0 == false { resetConfirmation.cancel() } })
      ) {
        Button(
          PodcastShowsViewPresentation.resetConfirmationConfirmLabel, role: .destructive
        ) {
          resetConfirmation.confirm()
          Task { await model.resetToAlphabetical() }
        }
        Button(PodcastShowsViewPresentation.resetConfirmationCancelLabel, role: .cancel) {
          resetConfirmation.cancel()
        }
      } message: {
        Text(PodcastShowsViewPresentation.resetConfirmationMessage)
      }
  }

  /// Called synchronously by `PodcastShowsHostView` before it changes the segmented picker. A
  /// visible reset alert belongs to this child, so changing source while it is up would strand the
  /// alert and lose the user's decision; leave the picker where it is until it resolves.
  private func prepareForSourceSwitch() -> Bool {
    guard resetConfirmation.isPresented == false else { return false }
    session.endEditing()
    return true
  }

  private func setEditing(_ editing: Bool) {
    withAnimation(PodcastShowsViewPresentation.editModeAnimation(reduceMotion: reduceMotion)) {
      if editing {
        session.beginEditing(order: modelOrder)
      } else {
        session.endEditing()
      }
    }
  }

  /// The followed menu's shape (`NativePodcastShowsToolbar`). Sort By never calls the model:
  /// Alphabetical asks before deleting the custom order, and Custom starts Edit Order.
  private var arrangeMenu: some View {
    Menu {
      PodcastShowsArrangeMenuItems.layoutSections(layout, episodeBadges: episodeBadgePreference)
      Section {
        PodcastShowsArrangeMenuItems.sortByPicker(
          selection: Binding(get: { model.sortMode }, set: chooseSortMode),
          modes: PodcastShowsViewPresentation.sortModeMenuOrder,
          label: PodcastShowsViewPresentation.sortModeLabel)
        if PodcastShowsViewPresentation.reorderIsOffered(isEditingAllowed: model.isEditingAllowed) {
          PodcastShowsArrangeMenuItems.editOrderButton { setEditing(true) }
        }
      }
    } label: {
      PodcastShowsArrangeMenuItems.label
    }
  }

  private func chooseSortMode(_ mode: PodcastShowSortMode) {
    switch PodcastShowsViewPresentation.sortChoice(
      mode, current: model.sortMode, isEditingAllowed: model.isEditingAllowed)
    {
    case .none: break
    case .confirmAlphabetical: resetConfirmation.request()
    case .beginEditing: setEditing(true)
    }
  }

  /// Server shows' local episode lists are usually incomplete, so a List row names only recent
  /// releases, from the badge counts, and states no total.
  private var serverActivity: PodcastLibraryActivity {
    PodcastLibraryActivity(
      counts: [:], needsAttention: { _ in false }, isRecentOnly: { _ in true },
      recentCount: {
        PodcastShowsViewPresentation.tileEpisodeBadgeCount(
          episodeBadges?.count(for: $0), isEditing: session.isEditing)
      })
  }

  private var content: some View {
    // The grid overlays the placeholder on the scroll host: it never becomes scroll content.
    AllShowsGrid(
      shows: shows,
      session: $session,
      placeholder: PodcastShowsViewPresentation.placeholder(for: model.state),
      coverClient: coverClient,
      paletteService: paletteService,
      playback: playback,
      actions: actions,
      onSelectShow: onSelectShow,
      onSearch: onSearch,
      onRetry: { Task { await model.refresh() } },
      commit: { order in
        await model.apply(order: order)
        // A rejected write leaves the observed order unchanged, so nothing would resync the
        // working order on its own, so snap it back to the persisted order here.
        if model.actionErrorMessage != nil { session.observe(order: modelOrder) }
      },
      // Reuses `PodcastShowsModel.move`, the funnel drag reordering also commits through.
      move: { itemID, destination in await model.move(itemID: itemID, to: destination) },
      density: layout?.density ?? .standard,
      activity: serverActivity,
      episodeBadges: episodeBadges,
      header: { header },
      editingOverlay: { _ in EmptyView() })
  }
}
