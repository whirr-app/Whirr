import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// `DownloadsView`'s list: the rows themselves, the placeholder over them, and the membership
/// mirror that gives a confirmed deletion its motion. Selection lives in `DownloadsView+Selection`
/// and the destructive storage controls in `DownloadsView+Storage`.
extension DownloadsView {
  var showsSplit: Bool {
    widthClass == .regular && !typeSize.isAccessibilitySize && !selectionEditMode.isEditing
      && nativeSubscriptionsEnabled && !observedRSSFeedIDs.isEmpty
      && DownloadsViewPresentation.usesSplit(width: availableWidth, podcastsOnly: podcastsOnly)
  }

  private func feedRows(detail: Bool = false) -> RSSDownloadsView {
    RSSDownloadsView(
      model: rssDownloadsModel, feeds: rssFeeds, homeWashProvider: homeWashProvider,
      coverClient: coverClient, onRequestDelete: { pendingDeletion = $0 },
      isSelecting: selectionEditMode.isEditing, expandedFeedIDs: $expandedFeedIDs,
      focusedFeedID: $focusedFeedID, split: showsSplit, showsDetail: detail)
  }

  @ViewBuilder private var adaptiveDownloads: some View {
    if showsSplit {
      VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
        HStack {
          VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
            Text(HomeCopy.downloadedTitle).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            DownloadsStorageTotalRow(storageModel: storageModel)
          }
          Spacer()
          Menu {
            Button(role: .destructive) {
              storageModel.requestPurgeAll()
            } label: {
              Label(StorageCopy.purgeAllAction, systemImage: "trash")
            }
            .accessibilityIdentifier(ScreenAccessibilityID.storageDeleteAllButton)
          } label: {
            Image(systemName: "ellipsis.circle").font(.title2)
              .frame(width: WhirrMetric.minimumTouchTarget, height: WhirrMetric.minimumTouchTarget)
          }
          .accessibilityLabel("More")
        }
        .padding(.horizontal, WhirrSpacing.medium)
        HStack(alignment: .top, spacing: WhirrSpacing.small) {
          downloadsList.frame(width: min(440, availableWidth * 0.38))
          Divider()
          feedRows(detail: true).frame(maxWidth: .infinity)
        }
      }
      .frame(maxWidth: 1160)
      .frame(maxWidth: .infinity)
      .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
    } else {
      downloadsList
    }
  }

  var content: some View {
    return
      adaptiveDownloads
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        availableWidth = $0
      }
      .onChange(of: showsSplit) { _, split in
        if !split, let focusedFeedID { expandedFeedIDs = [focusedFeedID] }
      }
      // An overlay, not a row: the placeholder must never become scroll content.
      .overlay {
        if let placeholder = statePlaceholder {
          placeholderView(placeholder)
            .allowsHitTesting(placeholder.allowsHitTesting)
        }
      }
  }
  var statePlaceholder: DownloadsViewPresentation.Placeholder? {
    // The eviction summary does not suppress a placeholder. It is durable, so it would defeat the
    // loading state on any device that has hit the ceiling, and leave the empty state as a lone
    // "Delete all" over no rows. A pass only deletes down to the cap, so the disclosure below is
    // reachable whenever downloads remain.
    DownloadsViewPresentation.placeholder(
      homeState: homeModel.state,
      hasLoadedDownloadedItems: storageModel.hasLoadedDownloadedItems,
      hasRows: visibleDownloadRows.isEmpty == false)
  }

  @ViewBuilder
  func placeholderView(
    _ placeholder: DownloadsViewPresentation.Placeholder
  ) -> some View {
    switch placeholder {
    case .loading:
      LoadingStateView(message: "Loading downloads…")
    case .empty:
      EmptyStateView(
        title: HomeCopy.downloadedTitle,
        message: HomeCopy.downloadedEmpty,
        systemImage: "arrow.down.circle")
    }
  }
  /// One list in both states. Selecting adds the checkmarks and takes each row's own controls
  /// away. The screen-level rows (banner, totals, eviction summary) stay and opt out of selection;
  /// only the two destructive footers leave, since batch removal is what selection is for.
  var downloadsList: some View {
    let isSelecting = selectionEditMode.isEditing
    let storageRowsByID = Dictionary(
      storageModel.rows.map { ($0.itemId, $0) }, uniquingKeysWith: { first, _ in first })
    return List(selection: isSelecting ? $selectedDownloadIDs : nil) {
      // Only with the Watch app installed, and out of the way while rows are being selected.
      if !isSelecting, watchCopies?.isWatchAppInstalled == true {
        NavigationLink {
          OnAppleWatchView(coverClient: coverClient)
        } label: {
          Label(OnAppleWatchPresentation.title, systemImage: "applewatch")
        }
        .selectionDisabled()
        .accessibilityIdentifier("downloads.onAppleWatch")
      }

      if statePlaceholder == nil {
        if storageModel.isQueuePausedForLowDisk {
          lowDiskBanner
            .selectionDisabled()
        }

        if !showsSplit {
          DownloadsStorageTotalRow(storageModel: storageModel)
            .selectionDisabled()
        }

        if let summary = storageModel.lastStorageCeilingSummary {
          Text(StorageCopy.storageCeilingEvictionSummary(summary))
            .font(WhirrTypeToken.caption.font)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
            .accessibilityIdentifier(ScreenAccessibilityID.storageCeilingSummary)
        }

        DownloadsDownloadingSection(
          activity: downloadActivity, downloadIntents: downloadIntents,
          washProvider: homeWashProvider, coverClient: coverClient)

        ForEach(downloadedHomeItems) { item in
          downloadRows(item, storageRow: storageRowsByID[item.serverItemId])
        }

        if nativeSubscriptionsEnabled {
          feedRows()
        }

        if !isSelecting {
          if storageModel.hasTombstonedEpisodeBytes {
            reclaimRemovedEpisodesButton
              .listRowSeparator(.hidden)
              .listRowBackground(Color.clear)
              .listRowInsets(
                EdgeInsets(
                  top: WhirrSpacing.medium, leading: WhirrSpacing.medium,
                  bottom: 0, trailing: WhirrSpacing.medium))
          }

          if !showsSplit {
            deleteAllButton
              .listRowSeparator(.hidden)
              .listRowBackground(Color.clear)
              .listRowInsets(
                EdgeInsets(
                  top: WhirrSpacing.medium, leading: WhirrSpacing.medium,
                  bottom: WhirrSpacing.large, trailing: WhirrSpacing.medium))
          }
        }
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .background(WhirrColorToken.editorialBackground.color.ignoresSafeArea())
    .primaryScrollEdgeEffect(role: selectionEditMode.isEditing ? .selecting : .titled)
    // Holds wash publication and cover revalidation until the list settles, as Home does: a
    // publication mid-fling re-renders every visible row.
    .onScrollPhaseChange { _, phase in
      homeWashProvider.setScrollInteractionActive(
        phase, source: homeWashProvider.scrollSource(for: .downloadsOuter))
    }
    .onDisappear { homeWashProvider.retireAllScrollSources() }
    .selectionMarkTint(isSelecting: isSelecting)
    .onChange(of: DownloadsViewPresentation.absItemIDs(from: storageModel.rows), initial: true) {
      _, itemIDs in
      mirrorRowMembership(wasEmpty: downloadedItemIDs.isEmpty) {
        downloadedItemIDs = Set(itemIDs)
      }
    }
    // Keyed on membership; the action reads the feeds, which is not a dependency of `body`.
    .onChange(of: observedRSSFeedIDs, initial: true) { old, new in
      focusedFeedID = DownloadsViewPresentation.focusedFeed(focusedFeedID, previous: old, available: new)
      mirrorRowMembership(wasEmpty: rssFeeds.isEmpty) {
        rssFeeds = nativeSubscriptionsEnabled ? rssDownloadsModel.feeds : []
      }
    }
    .accessibilityIdentifier(ScreenAccessibilityID.storageList)
  }

  /// Dormant while native subscriptions are off: the model, and the observation it opens, is not
  /// resolved at all.
  var observedRSSFeedIDs: [Int64] {
    nativeSubscriptionsEnabled ? rssDownloadsModel.feedIDs : []
  }

  func mirrorRowMembership(wasEmpty: Bool, _ write: () -> Void) {
    guard DownloadsViewPresentation.animatesRowMembershipChange(wasEmpty: wasEmpty) else {
      write()
      return
    }
    withAnimation(DownloadsViewPresentation.rowRemovalMotion(reduceMotion: reduceMotion), write)
  }

  /// A downloaded title's row and, beneath an open show, its episode rows. Siblings in the `List`,
  /// not children of the header, so each episode keeps its own swipe
  /// (`DownloadsViewPresentation.PodcastExpansion`).
  @ViewBuilder
  func downloadRows(_ item: HomeItem, storageRow: StorageModel.ItemRow?) -> some View {
    downloadRow(item, storageRow: storageRow)
    if item.category == .podcast, selectionEditMode.isEditing == false,
      expandedPodcastIDs.contains(item.serverItemId)
    {
      DownloadedPodcastEpisodesView(
        itemID: item.serverItemId,
        model: podcastShowModel(item.serverItemId),
        onRequestDelete: { pendingDeletion = $0 }
      )
    }
  }

  @ViewBuilder
  func downloadRow(_ item: HomeItem, storageRow: StorageModel.ItemRow?) -> some View {
    let presentation = HomeMoreItemRowPresentation(item: item, section: .downloaded)
    let mediaTypeText = presentation.metadataText
    let sizeText = storageRow.map {
      StorageCopy.itemSizeDetail(
        totalBytes: $0.completedBytes, removedEpisodeBytes: $0.tombstonedEpisodeBytes)
    }
    let isPodcast = item.category == .podcast
    let metadata =
      isPodcast
      ? DownloadsViewPresentation.showMetadata(
        episodeCount: storageRow?.completedEpisodeCount ?? 0, sizeText: sizeText)
      : [mediaTypeText, sizeText].compactMap { $0 }.joined(separator: " · ")
    let isExpanded = expandedPodcastIDs.contains(item.serverItemId)
    let isDeleting = storageRow?.isDeleting == true
    let isSelecting = selectionEditMode.isEditing

    let rowText = HomeMoreEditorialRowPresentation.text(from: presentation)

    WideCompactCard(
      item: item.washSubject,
      provider: homeWashProvider,
      coverClient: coverClient,
      title: presentation.title,
      subtitle: rowText.subtitle,
      metadata: metadata,
      // A show's count and size, as its metadata line prints them; a book's size.
      accessibilityLabel: [presentation.accessibilityLabel, isPodcast ? metadata : sizeText]
        .compactMap { $0 }
        .joined(separator: ", "),
      eyebrow: rowText.eyebrow,
      // A show header draws its hairline under the chevron too (`downloadsShowHeader`).
      showsSeparator: isPodcast == false || isSelecting,
      coverTitle: item.title,
      coverAuthor: item.author,
      inlineContent: { EmptyView() },
      trailingContent: { EmptyView() },
      bookZoomSource: bookZoomTransition?.source(
        item: item.itemSummary,
        occurrence: "downloads-\(bookZoomOccurrenceID.uuidString)/\(item.serverItemId)")
    ) { summaryRow in
      if isSelecting {
        // While selecting, the show's episodes go the way the open button and swipes do: the show
        // is ticked as a whole.
        summaryRow.contentShape(Rectangle())
      } else if isPodcast {
        podcastHeader(summaryRow, item: item, isExpanded: isExpanded, isDeleting: isDeleting)
      } else {
        Button {
          if bookZoomTransition?.selectBook(
            item.itemSummary,
            occurrence: "downloads-\(bookZoomOccurrenceID.uuidString)/\(item.serverItemId)",
            artworkRole: .libraryThumbnail, displaySize: Self.coverSize) != true
          {
            onSelectItem(item.itemSummary)
          }
        } label: {
          summaryRow
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens this title.")
        .downloadDeleteSwipeAction(
          label: "Remove downloads for \(item.title)",
          hint: "Asks for confirmation before removing.",
          isDeleting: isDeleting,
          carriesMenuTwin: false
        ) {
          storageModel.requestPurge(itemId: item.serverItemId, title: item.title)
        }
        .modifier(downloadRowMenu(item, isDeleting: isDeleting))
      }
    }
    .accessibilityIdentifier(ScreenAccessibilityID.storageRowPrefix + item.serverItemId)
    // Tagged in both states; the tag is inert while `List(selection:)` is nil.
    .tag(DownloadsViewPresentation.SelectionID.absItem(item.serverItemId))
    .selectionDisabled(!eligibleSelectionIDs.contains(.absItem(item.serverItemId)))
  }

  /// A show's header: a tap opens or closes its episode rows. The swipe is installed whether it is
  /// open or not (`DownloadsViewPresentation.installsPodcastDeleteSwipeAction`).
  func podcastHeader(
    _ summaryRow: some View, item: HomeItem, isExpanded: Bool, isDeleting: Bool
  ) -> some View {
    Button {
      toggleExpansion(of: item.serverItemId)
    } label: {
      summaryRow.downloadsShowHeader(isExpanded: isExpanded)
    }
    .buttonStyle(.plain)
    .accessibilityValue(DownloadsViewPresentation.expansionValue(isExpanded: isExpanded))
    .accessibilityHint(DownloadsViewPresentation.expansionHint(isExpanded: isExpanded))
    .downloadDeleteSwipeAction(
      label: "Remove downloads for \(item.title)",
      hint: "Asks for confirmation before removing.",
      isDeleting: isDeleting,
      carriesMenuTwin: false
    ) {
      storageModel.requestPurge(itemId: item.serverItemId, title: item.title)
    }
    .modifier(downloadRowMenu(item, isDeleting: isDeleting))
    .onAppear {
      // Opens the show's episode observation now, so its episodes are there (with a real height)
      // when it first opens.
      podcastShowModel(item.serverItemId)
    }
  }

  func toggleExpansion(of itemID: String) {
    withAnimation(DownloadsViewPresentation.expansionMotion(reduceMotion: reduceMotion)) {
      if expandedPodcastIDs.contains(itemID) {
        expandedPodcastIDs.remove(itemID)
      } else {
        expandedPodcastIDs.insert(itemID)
      }
    }
  }

  /// The shared item menu, closing with this screen's confirmed Delete (the swipe's menu twin) in
  /// place of the menu's own unconfirmed download entry.
  func downloadRowMenu(_ item: HomeItem, isDeleting: Bool) -> DownloadRowMenuModifier {
    DownloadRowMenuModifier(
      item: item, coverClient: coverClient, playback: playback, actions: actions,
      closingAction: ItemMenuClosingAction(
        title: MediaActionCopy.removeDownload.title,
        systemImage: MediaActionCopy.removeDownload.systemImage,
        isDisabled: isDeleting,
        action: { storageModel.requestPurge(itemId: item.serverItemId, title: item.title) }),
      onOpen: { onSelectItem(item.itemSummary) },
      onPresentReader: onPresentReader,
      onSearch: onSearch)
  }

  @discardableResult
  func podcastShowModel(_ itemID: String) -> PodcastShowModel {
    podcastShowModels.resolve(itemID) { makePodcastShowModel(itemID, .downloaded) }
  }

  /// Storage is the authority for membership. Waiting for its first snapshot, then intersecting it
  /// with Home's artwork-rich metadata, guarantees every row has the size from that same snapshot.
  /// Membership is read from the animated mirror, which trails the model by one update, so a row
  /// whose storage entry has gone shows no size for the frame it takes to leave.
  var downloadedHomeItems: [HomeItem] {
    homeModel.items.filter { downloadedItemIDs.contains($0.serverItemId) }
  }

  var visibleDownloadRows: [DownloadsViewPresentation.Row] {
    DownloadsViewPresentation.mergedRows(
      absItemIDs: DownloadsViewPresentation.absItemIDs(from: storageModel.rows),
      // Membership only: the feeds themselves change at every 2% of a transfer.
      rssFeedIDs: nativeSubscriptionsEnabled ? rssDownloadsModel.feedIDs : [],
      nativeSubscriptionsEnabled: nativeSubscriptionsEnabled)
  }
}

struct DownloadRowMenuModifier: ViewModifier {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let item: HomeItem
  let coverClient: any ArtworkServing
  let playback: PlaybackModel
  let actions: ItemActionsModel
  let closingAction: ItemMenuClosingAction
  let onOpen: () -> Void
  let onPresentReader: (String, String, ItemMediaCategory) -> Void
  let onSearch: (String) -> Void

  func body(content: Content) -> some View {
    #if DEBUG
      let _ = renderProbe?.count("DownloadRowMenuModifier")
    #endif
    content.itemContextMenu(
      ItemMenuSubject(
        item: item, coverClient: coverClient, playback: playback, actions: actions),
      placement: .downloadsRow,
      bookSurface: .downloads,
      closingAction: closingAction,
      onOpen: onOpen,
      onRead: { onPresentReader(item.serverItemId, item.title, item.category) },
      onSearch: onSearch)
  }
}
