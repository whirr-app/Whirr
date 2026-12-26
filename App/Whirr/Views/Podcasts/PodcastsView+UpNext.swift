import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// Up Next's inputs on the connected Podcasts root; the podcasts-only Home has none. The shell holds one
/// long-lived `ListeningQueueModel` for it (a second observer of the same store, not the player's
/// instance) because the queue sheet's Clear/Undo token must outlive the sheet.
struct PodcastsUpNext {
  let model: ListeningQueueModel
  /// Opens the book or show behind a queued row. The shell owns navigation; Home never reveals
  /// from the player.
  let onOpen: (ListeningIdentity, ItemMediaCategory) -> Void
  /// Opens the player from the queue's Now Playing card.
  var onOpenPlayer: () -> Void = {}
  /// A followed show's artwork source, for the queue's Now Playing cover and wash.
  var artworkSources: FollowedShowArtworkSources? = nil
}

extension PodcastsView {
  var rootSectionScope: PodcastsRootSectionScope { isPodcastsOnly ? .podcastsOnly : .connected }

  var visibleRootSections: [PodcastsRootSection] {
    PodcastsViewPresentation.visibleRootSections(
      hiddenSections: rootSectionPreferences.hiddenSections,
      sectionOrder: rootSectionPreferences.sectionOrder,
      scope: rootSectionScope)
  }

  /// The rows Up Next draws: none unless the layout shows the section, so a hidden Up Next never
  /// takes entries out of Continue Listening.
  var upNextRows: [ListeningQueueViewPresentation.Row] {
    guard let upNext, visibleRootSections.contains(.upNext) else { return [] }
    return PodcastsViewPresentation.upNextPreview(
      upNext.model.items, presentedRows: presentedQueueRows)
  }

  var continueListeningItems: [HomeItem] {
    PodcastsViewPresentation.continueListening(
      listeningModel.continueListening, excluding: upNextRows.map(\.identity))
  }

  @ViewBuilder
  func upNextSection(isFirst: Bool) -> some View {
    if let upNext {
      PodcastsUpNextSectionView(
        upNext: upNext,
        rows: upNextRows,
        presentedRows: $presentedQueueRows,
        coverClient: coverClient,
        playback: playback,
        paletteService: paletteService,
        horizontalInset: pageColumnInset
      )
      .padding(.top, HomePodcastsBrowseLayout.shelfTopSpacing(isFirst: isFirst))
    }
  }
}

/// The header, up to three compact rows, and the full queue sheet that See All raises. Its own
/// view so the sheet's presentation state does not sit on the whole Podcasts root.
struct PodcastsUpNextSectionView: View {
  let upNext: PodcastsUpNext
  let rows: [ListeningQueueViewPresentation.Row]
  @Binding var presentedRows: [ListeningQueueViewPresentation.Row]?
  let coverClient: any ArtworkServing
  let playback: PlaybackModel
  let paletteService: CoverPaletteService
  let horizontalInset: CGFloat

  @State private var isQueuePresented = false
  @State private var queueDetent = ListeningQueuePresentation.initialDetent
  @Environment(\.listenOfferStarts) private var listenOfferStarts

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      BrowseSectionHeaderView(
        title: PodcastsViewPresentation.upNextTitle,
        accessibilityHint: PodcastsViewPresentation.upNextHeaderHint,
        onSelect: {
          presentedRows = rows
          isQueuePresented = true
        }
      )
      .padding(.horizontal, horizontalInset)
      .padding(.bottom, HomePodcastsBrowseLayout.headerToContentSpacing)

      ForEach(rows) { row in
        rowView(row)
      }
    }
    .accessibilityIdentifier(PodcastsViewPresentation.upNextAccessibilityID)
    .onChange(of: upNext.model.items.contains { !$0.isTombstone }) { _, hasRows in
      if !hasRows { isQueuePresented = false }
    }
    .sheet(isPresented: $isQueuePresented, onDismiss: releasePreview) {
      ListeningQueueSheet(
        model: upNext.model,
        coverClient: coverClient,
        playback: playback,
        onOpen: { identity, category in
          isQueuePresented = false
          upNext.onOpen(identity, category)
        },
        onDismiss: { isQueuePresented = false },
        paletteService: paletteService,
        followedShowArtworkSources: upNext.artworkSources,
        onOpenNowPlaying: {
          isQueuePresented = false
          upNext.onOpenPlayer()
        }
      )
      .queueDetents(selection: $queueDetent)
    }
  }

  private func releasePreview() {
    presentedRows = nil
  }

  private func rowView(_ row: ListeningQueueViewPresentation.Row) -> some View {
    Button {
      playNow(row)
    } label: {
      HStack(spacing: WhirrSpacing.small) {
        CoverImageView(
          itemID: row.identity.itemID,
          title: row.itemTitle,
          displaySize: PlayerMetric.queueRowCoverSize,
          client: coverClient,
          source: row.providerArtworkSource,
          author: row.itemAuthor,
          role: .libraryThumbnail,
          revision: row.artworkRevision
        )
        .frame(width: PlayerMetric.queueRowCoverSize, height: PlayerMetric.queueRowCoverSize)
        .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          Text(row.primaryTitle)
            .font(WhirrTypeToken.headline.font)
            .foregroundStyle(WhirrColorToken.textPrimary.color)
            .lineLimit(2)
          if row.secondaryTitle.isEmpty == false {
            Text(row.secondaryTitle)
              .font(WhirrTypeToken.caption.font)
              .foregroundStyle(WhirrColorToken.textSecondary.color)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, horizontalInset)
      .padding(.vertical, WhirrSpacing.xxSmall)
      .frame(minHeight: WhirrMetric.minimumTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      [row.primaryTitle, row.secondaryTitle].filter { $0.isEmpty == false }.joined(separator: ", ")
    )
    .accessibilityHint(PodcastsViewPresentation.upNextRowHint)
  }

  /// The sheet's own Play Now, minus the player seed (Home has no expanded player to seed):
  /// `PlaybackModel` consumes the queue row on a successful start, so this never removes it.
  private func playNow(_ row: ListeningQueueViewPresentation.Row) {
    guard row.isSelectable, let item = upNext.model.items.first(where: { $0.id == row.id }) else {
      return
    }
    Task {
      let offers = item.chapter == nil ? listenOfferStarts : nil
      _ = await ListenOfferStarting.startReporting(
        offers, itemID: item.identity.itemID, episodeID: item.identity.episodeID,
        playback: playback
      ) {
        await playback.start(queueItem: item)
        return true
      }
    }
  }
}
