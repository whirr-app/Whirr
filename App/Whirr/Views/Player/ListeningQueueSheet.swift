import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The universal Up Next queue, raised from the player's Up Next quick action and from Home. A mixed
/// ordered list of future items only (Now Playing is a card above it, never a row), with
/// tap-to-play-now, reorder, swipes, a long-press menu per row, and an overflow Clear with its
/// transient Undo. It takes its colour from its anchor cover, never from its presenter (UN.2).
///
/// Presentation is a plain `.sheet` styled by `ListeningQueuePresentation`; a custom overlay or
/// second drag-dismiss would compete with the player's pull-down and `ScrollView`. The expanded
/// player owns `ListeningQueueModel` and hands it in, since its post-Clear restore token must
/// outlive this view's identity.
struct ListeningQueueSheet: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let model: ListeningQueueModel
  let coverClient: any ArtworkServing
  let playback: PlaybackModel
  /// Opening the book/show behind a queued row. Navigation is the caller's to perform; this view
  /// never touches `NavigationModel` itself.
  let onOpen: (ListeningIdentity, ItemMediaCategory) -> Void
  let onDismiss: () -> Void
  /// Supplies display-only row metadata to the expanded player before the asynchronous start
  /// resolves. The seed is keyed to the row identity and is reconciled against live playback by
  /// the shell after this sheet's native dismissal completes.
  var onPlayNowCommitted: (PlayerMetadataSeed) -> Void = { _ in }
  /// `.sheet` brings its own navigation bar and Close. `.inline` is the queue drawn in the expanded
  /// player's upper region, on the ambient canvas, where the Up Next quick action closes it. `.tab`
  /// is the podcasts-only mode's Up Next tab, inside the shell's own stack.
  var style: Style = .sheet
  var inlineCanvas: AmbientCanvas?
  @Environment(\.colorSchemeContrast) var queueContrast
  /// Resolves the anchor and Next card washes. Without it (the harness) the queue is neutral.
  var paletteService: CoverPaletteService? = nil
  /// A followed show's artwork source, which a playback bookmark does not carry.
  var followedShowArtworkSources: FollowedShowArtworkSources? = nil
  /// Tapping the Now Playing card. Closes the queue when nil; Home also opens the player.
  var onOpenNowPlaying: (() -> Void)? = nil
  /// The empty tab's way out, to Latest Episodes. Only `.tab` shows it.
  var onBrowseEpisodes: (() -> Void)? = nil
  /// False while the expanded player keeps its closed inline queue mounted. Closing it there is
  /// not a disappearance, so this stands in for one.
  var isShown = true

  enum Style: Equatable {
    case sheet
    case inline
    /// The root of a shell tab. It must not add a `NavigationStack`: the shell's stack already
    /// wraps it, and a nested one would take the pushes meant for the tab.
    case tab
  }

  /// Scopes the transient Undo to the presentation that cleared and to the Undo window:
  /// `ListeningQueueModel.canUndoClear` (which must survive this view's identity) is checked on
  /// read and has no dismissal or expiry signal of its own, so this resets on disappear and once
  /// the window closes.
  @State var didClear = false
  /// One per Clear, so a second Clear restarts the window rather than inheriting the first's.
  @State private var clearCount = 0
  /// Bumped once per edit the listener completed here, so the sheet can tap for it. A counter
  /// rather than `model.items`: the queue also changes when playback consumes the head or a sync
  /// lands, and neither is the listener's edit to confirm. Two identical edits in a row are still
  /// two distinct values, so the second one taps.
  @State private var editTick = 0
  @AccessibilityFocusState var isUndoFocused: Bool
  /// Washes by item: the anchor cover's and the Next card's (`ListeningQueueSheet+Wash.swift`).
  @State var washes: [String: CoverWash] = [:]
  @Environment(\.dynamicTypeSize) var dynamicTypeSize
  @Environment(\.displayScale) var displayScale
  /// The active smart list run. Optional because the harness mounts the sheet without a shell.
  @Environment(SmartListRunModel.self) var smartListRun: SmartListRunModel?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.listenOfferStarts) private var listenOfferStarts
  @Environment(\.offlineAvailability) var offlineAvailability

  /// The series suggestion refreshes when playback moves on or the queue is shown again, never while
  /// a kept-mounted inline queue is closed.
  private struct SeriesSuggestionKey: Equatable {
    let nowPlaying: ListeningIdentity?
    let isShown: Bool
  }

  private var content: ListeningQueueSheetPresentation.Content {
    ListeningQueueSheetPresentation.content(
      state: model.state, offersUndo: didClear && model.canUndoClear)
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ListeningQueueSheet")
    #endif
    container
      .tint(accent)
      .environment(\.coverAccent, accent)
      .alert(
        ListeningQueueSheetPresentation.errorAlertTitle,
        isPresented: Binding(
          get: { model.actionErrorMessage != nil },
          set: { if $0 == false { model.dismissActionError() } })
      ) {
        Button("OK", role: .cancel) { model.dismissActionError() }
      } message: {
        Text(model.actionErrorMessage ?? "")
      }
      .sensoryFeedback(ItemActionHaptics.mutation, trigger: editTick)
      .task(id: clearCount) {
        guard didClear else { return }
        try? await Task.sleep(for: ListeningQueueSheetPresentation.clearedPanelLifetime)
        if Task.isCancelled == false { didClear = false }
      }
      .onDisappear { didClear = false }
      .onChange(of: isShown) { _, shown in
        if shown == false { didClear = false }
      }
      .task(id: SeriesSuggestionKey(nowPlaying: playback.nowPlayingIdentity, isShown: isShown)) {
        guard isShown else { return }
        await model.refreshSeriesSuggestion(nowPlaying: playback.nowPlayingIdentity)
      }
      // The sheet covers the player, so it shows an ask raised from inside it.
      .listenOfferStartPrompts(listenOfferStarts, isActive: style == .sheet)
      .sensoryFeedback(trigger: model.actionErrorMessage) { _, newMessage in
        newMessage == nil ? nil : ItemActionHaptics.failure
      }
  }

  @ViewBuilder private var container: some View {
    switch style {
    case .sheet:
      // Solid at every detent, in the system's own sheet colour, so `.medium` matches `.large`:
      // the Now Playing and Next cards' washes over the system glass stacked two transparencies on
      // whatever the sheet covers. No cover tint: it would clash with the cards' own washes.
      NavigationStack {
        contentBody
          .navigationTitle(ListeningQueueSheetPresentation.title)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            // Not `navigationSubtitle`: the bar draws that vibrant over its glass, so it reads
            // faint and its tone shifts as the sheet changes detent.
            ToolbarItem(placement: .principal) {
              titleStack(alignment: .center)
            }
            ToolbarItem(placement: .topBarTrailing) {
              overflowMenu
            }
            ToolbarItem(placement: .topBarLeading) {
              Button(role: .close, action: onDismiss)
                // Chrome stays neutral: `body` tints the whole tree with the cover's accent.
                .tint(.primary)
            }
          }
      }
      .presentationBackground(WhirrColorToken.surfacePrimary.color)
    case .tab:
      tabContent
        .background { WhirrColorToken.editorialBackground.color.ignoresSafeArea() }
        .toolbar {
          // Beside the shell's Settings, which holds the outside edge.
          ToolbarItem(placement: .topBarTrailing) {
            overflowMenu
          }
        }
    case .inline:
      VStack(spacing: 0) {
        inlineTitleRow
        contentBody
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  /// The inline queue's stand-in for the navigation bar: its name and total, and the overflow menu.
  private var inlineTitleRow: some View {
    HStack(spacing: WhirrSpacing.small) {
      titleStack(alignment: .leading)
      Spacer(minLength: 0)
      overflowMenu
    }
    .padding(.horizontal, WhirrSpacing.large)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
  }

  /// "Up Next" over "2 items · 6 hr 26 min", in the sheet's bar and the inline title row alike.
  /// The total takes the queue's own secondary colour, so it reads the same at every detent.
  func titleStack(alignment: HorizontalAlignment, large: Bool = false) -> some View {
    VStack(alignment: alignment, spacing: 0) {
      Text(ListeningQueueSheetPresentation.title)
        .font(large ? WhirrTypeToken.display.font : WhirrTypeToken.headline.font)
        .accessibilityAddTraits(.isHeader)
      if let headerSummary {
        Text(headerSummary.text)
          .font((large ? WhirrTypeToken.subheadline.font : WhirrTypeToken.caption.font).monospacedDigit())
          .foregroundStyle(WhirrMetadataProminence.queueRowSubtitle.adaptiveStyle)
          .accessibilityLabel(headerSummary.accessibilityLabel)
      }
    }
  }

  /// Rows sit clear on what is behind them: the player's ambient canvas inline, the sheet's solid
  /// background, the tab's editorial background. Only the Now Playing and Next rows paint cards.
  var rowBackground: Color? { .clear }

  var headerSummary: ListeningQueueSheetPresentation.HeaderSummary? {
    model.state == .loaded
      ? ListeningQueueSheetPresentation.headerSummary(
        rows: ListeningQueueViewPresentation.rows(model.items))
      : nil
  }

  var showsHeaderRow: Bool {
    ListeningQueueSheetPresentation.showsHeaderRow(style: style, summary: headerSummary)
  }

  /// What sits above the queue: the tab's total, the Now Playing card outside the player, and the
  /// hand-off line everywhere.
  var hasLeadingSection: Bool { showsHeaderRow || showsNowPlayingCard || handOffLine != nil }

  var queueLayout: ListeningQueueSheetPresentation.Layout {
    ListeningQueueSheetPresentation.layout(
      content: content, run: smartListRun?.run, series: model.seriesSuggestion)
  }

  var contentBody: some View {
    queueContent(queueLayout)
      .task(id: washRequest) { await resolveWashes(washRequest) }
  }

  @ViewBuilder private func queueContent(_ layout: ListeningQueueSheetPresentation.Layout) -> some View {
    if layout.isSectioned || hasLeadingSection {
      sectionedList(layout)
    } else {
      // Loading, empty, cleared and the list crossfade rather than cut.
      ZStack {
        stateBody(layout.content)
          .id(layout.content)
          .transition(.opacity)
      }
      .animation(
        PlayerMotion.readoutSwapAnimation(reduceMotion: reduceMotion), value: layout.content)
    }
  }

  @ViewBuilder private func stateBody(_ content: ListeningQueueSheetPresentation.Content)
    -> some View
  {
    switch content {
    case .loading:
      LoadingStateView(message: ListeningQueueModel.State.loading.copyText)
    case .empty:
      // The symbol state centres itself; the editorial panel hangs from the top.
      emptyPanel
        .padding(.horizontal, WhirrSpacing.large)
        .frame(maxHeight: .infinity, alignment: .top)
    case .cleared:
      clearedBanner
    case .rows:
      queueList
    }
  }

  /// When Up Next starts for the playing audiobook. Read without the playhead, so neither the
  /// menu nor the rows redraw on a tick.
  var chapterHandOff: ListeningQueueSheetPresentation.ChapterHandOff? {
    ListeningQueueSheetPresentation.chapterHandOff(
      handOffItemID: playback.chapterHandOffItemID,
      items: model.items, playingQueueChapter: playback.playingQueueChapter,
      upNextAfterChapter: playback.upNextAfterChapter)
  }

  /// No confirmation. Clearing never touches Now Playing: nothing here stops or reloads the
  /// session, and the store only removes future rows.
  @ViewBuilder private var overflowMenu: some View {
    let showsClear = ListeningQueueSheetPresentation.showsClearAction(state: model.state)
    let run = smartListRun?.run.map(ListeningQueueSheetPresentation.runSection(for:))
    if showsClear || run != nil {
      Menu {
        if let run {
          Button(role: .destructive) {
            Task { await smartListRun?.stop() }
          } label: {
            Label(run.stopLabel, systemImage: "stop.circle")
          }
          .accessibilityHint(run.stopHint)
          .accessibilityIdentifier(PlayerAccessibilityID.queueStopSmartList)
        }
        if showsClear {
          Button(role: .destructive) {
            edit {
              await model.clear()
              didClear = true
              clearCount += 1
            }
          } label: {
            Label(ListeningQueueSheetPresentation.clearLabel, systemImage: "trash")
          }
          .accessibilityHint(ListeningQueueSheetPresentation.clearHint)
          .accessibilityIdentifier(PlayerAccessibilityID.queueClear)
        }
      } label: {
        Image(systemName: "ellipsis")
          .frame(
            minWidth: WhirrMetric.minimumTouchTarget, minHeight: WhirrMetric.minimumTouchTarget)
      }
      // Chrome, like the close button: neutral, not the cover accent `body` tints the tree with.
      .tint(.primary)
      .accessibilityLabel(ListeningQueueSheetPresentation.overflowLabel)
      .accessibilityHint(ListeningQueueSheetPresentation.overflowHint)
    }
  }

  /// Starts through `PlaybackModel`, which consumes the queue row itself on a successful start
  /// (`acknowledgeStarted`). This view never removes the row it just played, so a failed start
  /// leaves it where it was. The start names the row, since a book may hold several chapter rows.
  /// `swapping` also returns what was playing to the front of Up Next once the start succeeds.
  func playNow(_ row: ListeningQueueViewPresentation.Row, swapping: Bool = false) {
    guard row.isSelectable, let item = model.items.first(where: { $0.id == row.id }) else { return }
    let seed = ListeningQueueSheetPresentation.playerSeed(for: row)
    Task {
      // A whole-book row asks first; a chapter row names its own place.
      let offers = item.chapter == nil ? listenOfferStarts : nil
      _ = await ListenOfferStarting.startReporting(
        offers, itemID: item.identity.itemID, episodeID: item.identity.episodeID,
        playback: playback
      ) {
        onPlayNowCommitted(seed)
        if swapping {
          await playback.swap(toQueueItem: item)
        } else {
          await playback.start(queueItem: item)
        }
        return true
      }
      let outcome = ListeningQueueSheetPresentation.playNowOutcome(
        requested: row.identity,
        nowPlaying: playback.nowPlayingIdentity,
        startFailureMessage: playback.startFailureMessage)
      if outcome == .dismiss {
        onDismiss()
      }
    }
  }

  func remove(_ row: ListeningQueueViewPresentation.Row) {
    edit { await model.remove(rowID: row.id) }
  }

  func move(_ row: ListeningQueueViewPresentation.Row, to position: Int) {
    edit { await model.move(rowID: row.id, to: position) }
  }

  /// Runs one queue edit and confirms it with a tap. `ListeningQueueModel` reports a failed edit by
  /// raising `actionErrorMessage` rather than throwing, so that, not the absence of an error from
  /// the call, says whether the edit landed. A failure gets the alert's own `.error` instead and
  /// must not also tap as though it had worked.
  func edit(_ mutate: @escaping () async -> Void) {
    Task {
      await mutate()
      guard model.actionErrorMessage == nil else { return }
      editTick += 1
    }
  }

  func move(
    rows: [ListeningQueueViewPresentation.Row], from source: IndexSet, to destination: Int
  ) {
    guard let first = source.first, let row = rows.indices.contains(first) ? rows[first] : nil,
      let resolved = ListeningQueueSheetPresentation.moveDestination(
        from: first, to: destination)
    else { return }
    move(row, to: resolved)
  }
}
