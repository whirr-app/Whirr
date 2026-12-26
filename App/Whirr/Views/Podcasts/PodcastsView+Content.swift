import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

extension PodcastsView {
  /// What the page draws this update, resolved once so the stack, its placeholder and its wash
  /// preload agree.
  struct ContentFacts {
    /// Merged once, uncapped, so the footer can count what the preview leaves out.
    let allShows: [ItemSummary]
    /// A prefix of `allShows`, exactly as a capped merge would return it.
    let showsPreview: [ItemSummary]
    let feedFailure: PodcastsViewPresentation.FeedFailure?
    let placeholder: PodcastsViewPresentation.Placeholder?
    let washSubjects: [EditorialWashSubject]

    var showsSectionIsReachable: Bool { showsPreview.isEmpty == false }
  }

  var content: some View {
    let facts = contentFacts
    return contentStack(facts)
      .scrollContentBackground(.hidden)
      .scrollIndicators(.hidden, axes: .vertical)
      .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
      .onGeometryChange(for: CGFloat.self) { geometry in
        geometry.size.width
      } action: { _, width in
        availableWidth = width
      }
      // A later automatic pass that succeeds answers the pull's failure too.
      .onChange(of: feedRefreshFailed) { _, failed in
        if failed == false { pulledFeedRefreshFailed = false }
      }
      .primaryScrollEdgeEffect()
      .onScrollPhaseChange { _, phase in
        homeWashProvider.setScrollInteractionActive(
          phase, source: homeWashProvider.scrollSource(for: .podcastsOuter))
      }
      // An overlay, not list content: the placeholder must never add height to the scroll host.
      .overlay {
        if facts.feedFailure != .page, let placeholder = facts.placeholder {
          placeholderView(placeholder, filter: filter)
            .padding(.top, filterRowHeight)
            .allowsHitTesting(
              placeholder.allowsHitTesting(
                emptyStateHasActions: emptyStateContent(for: filter).actionLabel != nil))
        }
      }
      // Owned by the page so it starts on appear, not when a lazy row is built. Keyed on the
      // show/item-ID set so episode-only or player/model ticks don't rerun it; filters without
      // the episode list give an empty set, which the guard makes a no-op.
      .task(id: Set(facts.washSubjects)) {
        await preloadWashes(facts)
      }
  }

  var contentFacts: ContentFacts {
    let allShows = PodcastsViewPresentation.showsSectionShows(
      nativeShows: nativeShows,
      nativeMode: nativeShowsModel.sortMode,
      serverShows: visibleServerShows,
      serverMode: showsModel.sortMode,
      nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
      hasIncludedPodcastLibrary: hasIncludedPodcastLibrary)
    let showsPreview = Array(
      allShows.prefix(
        PodcastsViewPresentation.showsSectionLimit(
          filter: filter, columnWidth: pageColumnWidth, horizontalSizeClass: horizontalSizeClass,
          isAccessibilitySize: dynamicTypeSize.isAccessibilitySize, density: showsDensity)))
    let feedFailure = PodcastsViewPresentation.feedFailure(
      isPodcastsOnly: isPodcastsOnly, rootRefreshFailed: feedRefreshFailed,
      pulledRefreshFailed: pulledFeedRefreshFailed, hasFollowedShows: !nativeShows.isEmpty,
      hasEpisodes: !latestModel.podcastEpisodes.isEmpty)
    return ContentFacts(
      allShows: allShows,
      showsPreview: showsPreview,
      feedFailure: feedFailure,
      placeholder: placeholder(showsSectionIsReachable: showsPreview.isEmpty == false),
      washSubjects: PodcastsViewPresentation.latestEpisodeWashSubjects(
        for: filter, episodes: latestModel.podcastEpisodes))
  }

  private func placeholder(showsSectionIsReachable: Bool) -> PodcastsViewPresentation.Placeholder? {
    // A list is content: a tab whose only content is a smart list must not draw the empty state
    // over it. The mode counts only what draws: its collection lives in Library, so followed
    // shows under a hidden Your Shows are not Home content (`podcastsOnlyPlaceholder`).
    let hasContent =
      isPodcastsOnly
      ? drawnRootSections(showsSectionIsReachable: showsSectionIsReachable).isEmpty == false
      : PodcastsViewPresentation.hasRootContent(
        hasContinueListening: listeningModel.continueListening.isEmpty == false,
        hasLatestEpisodes: latestModel.podcastEpisodes.isEmpty == false,
        hasSmartLists: smartListCount > 0,
        hasUpNext: upNextRows.isEmpty == false,
        hasSavedForLater: listeningModel.savedForLater.isEmpty == false,
        hasRecentlyFinished: finishedEntries.isEmpty == false,
        showsSectionIsReachable: showsSectionIsReachable)
    let hasFilterContent: Bool
    switch filter {
    case .all: hasFilterContent = hasContent
    case .yourShows: hasFilterContent = showsSectionIsReachable
    case .downloaded: hasFilterContent = downloadedShows.isEmpty == false
    }

    let sharedPlaceholder = PodcastsViewPresentation.placeholder(
      for: filter,
      continueListening: listeningModel.state,
      latestEpisodes: latestModel.state,
      shows: showsModel.state,
      nativeShows: nativeShowsModel.state,
      rssDownloadsHaveLoaded: rssDownloadsHaveLoaded,
      nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
      hasIncludedPodcastLibrary: hasIncludedPodcastLibrary,
      hasContent: hasFilterContent)
    guard isPodcastsOnly else { return sharedPlaceholder }
    return PodcastsViewPresentation.podcastsOnlyPlaceholder(
      sharedPlaceholder, followedShowCount: followedShowCount,
      visibleSectionsAreEmpty: visibleRootSections.isEmpty)
  }

  /// A stack, not a `List`, for the reason Home gives (`HomeView.content`): on iOS 27 a card menu
  /// inside a list cell does not present, and a cell holding several cards resolves them as one.
  /// Here every card owns its own menu and no row needs hosting.
  private func contentStack(_ facts: ContentFacts) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if hidesFilterPicker == false {
          filterPicker
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              filterRowHeight = $0
            }
            .padding(.top, HomePodcastsBrowseLayout.filterRowTopSpacing)
        }

        switch facts.feedFailure {
        case .page: feedFailure
        case .inline: feedCheckNotice
        case nil: EmptyView()
        }

        // In the stack, under the filter row: the placeholder overlay clears only that row, so
        // the card is never offered while a placeholder is due.
        if let notificationModel {
          PodcastNotificationOfferCard(
            model: notificationModel, marking: notificationOffer,
            nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
            hasFollowedShows: nativeShows.isEmpty == false,
            filterShowsOffer: PodcastsViewPresentation.showsNotificationOffer(for: filter),
            hasPlaceholder: facts.feedFailure == .page || facts.placeholder != nil,
            horizontalInset: pageColumnInset)
        }

        filterContent(
          shows: facts.showsPreview, totalShowCount: facts.allShows.count,
          showsSectionIsReachable: facts.showsSectionIsReachable
        )
        .transition(.opacity)
        listeningStatsSection
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      // Scoped to the content, never the container (see `filterChangeMotion`).
      .animation(
        PodcastsViewPresentation.filterChangeMotion(reduceMotion: reduceMotion), value: filter
      )
      .swipeActionsContainerWhereSupported()
    }
  }

  /// Connected mode's one-line notice after a pull whose feed check failed. The server's shows and
  /// episodes are still on the page, so this names only the followed shows and offers Retry.
  private var feedCheckNotice: some View {
    HStack(spacing: WhirrSpacing.small) {
      Label(
        "Couldn't check your followed shows for new episodes.",
        systemImage: "exclamationmark.triangle"
      )
      .font(.footnote)
      .foregroundStyle(.secondary)
      Spacer(minLength: 0)
      if retryingFeeds {
        ProgressView()
      } else {
        Button("Retry") { Task { await refreshPodcasts() } }
          .font(.footnote.weight(.semibold))
      }
    }
    .padding(.horizontal, pageColumnInset)
    .padding(.vertical, WhirrSpacing.small)
  }

  @ViewBuilder
  private var feedFailure: some View {
    if retryingFeeds {
      LoadingStateView(message: "Refreshing podcasts…")
        .frame(maxWidth: .infinity)
    } else {
      ErrorStateView(
        title: "Couldn't Refresh Podcasts",
        message: "Your shows are still in Library. Try refreshing their episodes again.",
        systemImage: "exclamationmark.triangle", retryTitle: "Retry"
      ) {
        Task { await refreshPodcasts() }
      }
    }
  }

  /// One batched records-only preload, published as a single mutation before the user can
  /// scroll: warm items across all three sections are colored from the first frame. Only record
  /// misses take the lazy (idle-deferred) resolution path below.
  private func preloadWashes(_ facts: ContentFacts) async {
    await homeWashProvider.preloadCachedWashes(
      facts.washSubjects
        + listeningModel.continueListening.map(\.washSubject)
        + facts.showsPreview.map(\.washSubject))
    guard facts.washSubjects.isEmpty == false else { return }
    homeWashProvider.request(
      facts.washSubjects,
      intent: .bulk,
      displaySize: PodcastsViewPresentation.episodeThumbnailSize,
      displayScale: displayScale,
      artworkRole: .libraryThumbnail)
  }
}
