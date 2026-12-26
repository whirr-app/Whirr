import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

enum RSSDownloadsViewPresentation {
  static let episodeDeleteMessage = DownloadsViewPresentation.episodeDeleteMessage

  /// The accent line above the title: the feed's author, as a server podcast row shows it. `nil`
  /// for a feed without one, so the row omits the line rather than repeating the "Podcast" badge
  /// that already opens the metadata line.
  static func feedEyebrow(author: String?) -> String? {
    guard let author, author.isEmpty == false else { return nil }
    return author
  }

  /// "3 episodes · 51.5 MB": the shape a server show's header uses.
  static func feedMetadata(episodeCount: Int, totalBytes: Int64) -> String {
    DownloadsViewPresentation.showMetadata(
      episodeCount: episodeCount,
      sizeText: StorageCopy.itemSizeDetail(totalBytes: totalBytes, removedEpisodeBytes: 0))
  }

  static func feedDeleteAction(title: String) -> String {
    "Remove downloads for \(title)"
  }

  static func episodeDeleteTitle(title: String) -> String {
    DownloadsViewPresentation.episodeDeleteTitle(title: title)
  }

  /// The episode row's title without its leading episode number, which moves to `episodeDetail`.
  static func episodeTitle(_ rawTitle: String) -> String {
    NumberedEpisodeTitle(rawTitle).title
  }

  /// An unfinished episode's second line: its transfer status, ended by "Ep 247" when the title
  /// carried a number.
  static func episodeDetail(rawTitle: String, status: String) -> String {
    PodcastCopy.trailingNumbered(status, episodeNumber: NumberedEpisodeTitle(rawTitle).number)
  }

  /// A finished episode's second line: its date and length, as a server episode's reads. Being
  /// downloaded is what this list is, so it does not say so.
  static func completedEpisodeDetail(
    rawTitle: String, publishedAt: Date?, durationSeconds: Double?, spoken: Bool = false
  ) -> String {
    DownloadsViewPresentation.episodeDetail(
      publishedAt: publishedAt, durationSeconds: durationSeconds,
      episodeNumber: NumberedEpisodeTitle(rawTitle).number, spoken: spoken)
  }
}

/// The device-owned side of Downloads. Feeds are rows of the same `List` as the server-owned
/// items, with the same summary row, card wash and delete swipe, so the two sources look alike.
///
/// Presents nothing: deletions go up as a `PendingDownloadDeletion` for `DownloadsView` to
/// confirm, since an alert modifier on a row group in a `List` lands on every row and cancels
/// itself (`DownloadsViewPresentation.EpisodeDeleteConfirmationHost`).
struct RSSDownloadsView: View {
  let model: RSSDownloadsModel
  /// The screen's animated mirror of `model.feeds`, taken only when the membership changes: a row
  /// removal only animates when that change carries the transaction
  /// (`DownloadsViewPresentation.rowRemovalMotion`). It decides which rows exist; what they show
  /// is read live here.
  let feeds: [RSSDownloadedFeed]
  let homeWashProvider: HomeWashProvider
  let coverClient: any ArtworkServing
  let onRequestDelete: (PendingDownloadDeletion) -> Void
  var isSelecting = false

  /// The screen keeps focus through resizing. Each feed view is the header row alone, so
  /// that `.equatable()` and the selection tag wrap one `List` row and never the episode rows.
  /// Each row's `List` traits and swipe go on outside `.equatable()`: `List` does not read them
  /// from inside an `EquatableView`, and the row would take the system inset, separator and fill.
  @Binding var expandedFeedIDs: Set<Int64>
  @Binding var focusedFeedID: Int64?
  let split: Bool
  let showsDetail: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// A feed is a header row, and while it is open its episodes are rows of their own beneath it,
  /// as a server show's are (`DownloadsViewPresentation.PodcastExpansion`). While selecting the
  /// header is the selectable unit: ticking it takes the whole feed's downloads, as
  /// `DownloadsViewPresentation.selectionPlan` treats a parent owning its children.
  var body: some View {
    if showsDetail {
      detail
    } else {
      headers
    }
  }

  @ViewBuilder private var headers: some View {
    // Read here rather than on the screen: a transfer replaces the feeds at every 2% step. A row
    // that is leaving keeps the mirrored value for its exit.
    let live = Dictionary(model.feeds.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    ForEach(feeds) { mirrored in
      let feed = live[mirrored.id] ?? mirrored
      let isExpanded = split ? focusedFeedID == feed.id : expandedFeedIDs.contains(feed.id)
      RSSDownloadedFeedRow(
        feed: feed, isSelecting: isSelecting, isExpanded: isExpanded, split: split,
        homeWashProvider: homeWashProvider, coverClient: coverClient,
        onToggle: { toggle(feed.id) }
      )
      // Only the feed whose transfer moved redraws; every other row compares equal.
      .equatable()
      .plainArtworkListRow()
      .modifier(
        FeedDeleteSwipe(
          feed: feed, isInstalled: isSelecting == false, model: model,
          onRequestDelete: onRequestDelete)
      )
      .tag(DownloadsViewPresentation.SelectionID.rssFeed(feed.id))
      .selectionDisabled(feed.episodes.allSatisfy { $0.state == .deleting })
      if !split, isExpanded, !isSelecting {
        episodeRows(feed)
      }
    }
  }

  @ViewBuilder private var detail: some View {
    if let feed = model.feeds.first(where: { $0.id == focusedFeedID }) {
      List {
        HStack(spacing: WhirrSpacing.medium) {
          CoverImageView(
            itemID: feed.artworkItemID, title: feed.title, displaySize: 88,
            client: coverClient, source: feed.providerArtworkSource, author: feed.author, revision: .unversioned
          )
          .frame(width: 88, height: 88)
          .clipShape(.rect(cornerRadius: 10))
          VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
            Text(feed.title).font(.title2.bold())
            Text(
              RSSDownloadsViewPresentation.feedMetadata(episodeCount: feed.episodes.count, totalBytes: feed.totalBytes)
            )
            .foregroundStyle(.secondary)
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .listRowBackground(Color.clear)
        episodeRows(feed)
      }
      .id(feed.id)
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
    }
  }

  private func episodeRows(_ feed: RSSDownloadedFeed) -> some View {
    ForEach(feed.episodes) { episode in
      RSSDownloadedEpisodeRow(feedID: feed.id, episode: episode, isDetail: showsDetail)
        .equatable()
        .downloadedEpisodeListRowTraits(
          leading: split ? WhirrSpacing.medium : DownloadsViewPresentation.episodeRowLeadingInset
        )
        .downloadDeleteSwipeAction(
          label: "Remove \(episode.title)",
          hint: "Asks for confirmation before removing this downloaded episode.",
          isDeleting: episode.state == .deleting
        ) {
          onRequestDelete(
            PendingDownloadDeletion(
              id: "episode-\(feed.id)-\(episode.id)",
              alertTitle: RSSDownloadsViewPresentation.episodeDeleteTitle(title: episode.title),
              message: RSSDownloadsViewPresentation.episodeDeleteMessage
            ) {
              await model.purgeEpisodeDownload(feedId: feed.id, episodeID: episode.id)
            })
        }
    }
  }

  /// A feed header's Remove swipe, installed while not selecting (the header is then ticked whole).
  private struct FeedDeleteSwipe: ViewModifier {
    let feed: RSSDownloadedFeed
    let isInstalled: Bool
    let model: RSSDownloadsModel
    let onRequestDelete: (PendingDownloadDeletion) -> Void

    func body(content: Content) -> some View {
      if isInstalled {
        content.downloadDeleteSwipeAction(
          label: RSSDownloadsViewPresentation.feedDeleteAction(title: feed.title),
          hint: "Asks for confirmation before removing."
        ) {
          onRequestDelete(
            PendingDownloadDeletion(
              id: "feed-\(feed.id)",
              alertTitle: StorageCopy.purgeItemTitle,
              message: StorageCopy.purgeItemMessage(title: feed.title)
            ) {
              await model.purgeItemDownload(feedId: feed.id)
            })
        }
      } else {
        content
      }
    }
  }

  private func toggle(_ feedID: Int64) {
    focusedFeedID = feedID
    guard !split else { return }
    withAnimation(DownloadsViewPresentation.expansionMotion(reduceMotion: reduceMotion)) {
      if expandedFeedIDs.contains(feedID) {
        expandedFeedIDs.remove(feedID)
      } else {
        expandedFeedIDs.insert(feedID)
      }
    }
  }
}

/// One feed's header row.
private struct RSSDownloadedFeedRow: View, Equatable {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let feed: RSSDownloadedFeed
  let isSelecting: Bool
  let isExpanded: Bool
  let split: Bool
  let homeWashProvider: HomeWashProvider
  let coverClient: any ArtworkServing
  let onToggle: () -> Void

  /// What the row draws. The wash provider is the screen's, compared by identity; the
  /// cover client and the callbacks are the same for every row and capture nothing that changes.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.feed == rhs.feed && lhs.isSelecting == rhs.isSelecting
      && lhs.isExpanded == rhs.isExpanded && lhs.split == rhs.split
      && lhs.homeWashProvider === rhs.homeWashProvider
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("DownloadedFeedRow")
    #endif
    let metadata = RSSDownloadsViewPresentation.feedMetadata(
      episodeCount: feed.episodes.count, totalBytes: feed.totalBytes)

    // The feed's wash subject carries the canonical `rss:` item id and the feed's artwork source,
    // which is what lets the card colour a device-owned show the way it colours a server one.
    WideCompactCard(
      item: feed.washSubject,
      provider: homeWashProvider,
      coverClient: coverClient,
      title: feed.title,
      subtitle: nil,
      metadata: metadata,
      accessibilityLabel: [feed.title, feed.author, metadata]
        .compactMap { $0 }
        .joined(separator: ", "),
      eyebrow: RSSDownloadsViewPresentation.feedEyebrow(author: feed.author),
      // A header draws its hairline under the chevron too (`downloadsShowHeader`).
      showsSeparator: isSelecting,
      coverAuthor: feed.author,
      inlineContent: { EmptyView() },
      trailingContent: { EmptyView() }
    ) { summaryRow in
      if isSelecting {
        summaryRow.contentShape(Rectangle())
      } else if split {
        Button(action: onToggle) {
          summaryRow.padding(.horizontal, WhirrSpacing.small)
            .background {
              if isExpanded { RoundedRectangle(cornerRadius: 12).fill(.fill.tertiary) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isExpanded ? .isSelected : [])
      } else {
        Button(action: onToggle) {
          summaryRow.downloadsShowHeader(isExpanded: isExpanded)
        }
        .buttonStyle(.plain)
        .accessibilityValue(DownloadsViewPresentation.expansionValue(isExpanded: isExpanded))
        .accessibilityHint(DownloadsViewPresentation.expansionHint(isExpanded: isExpanded))
      }
    }
    .accessibilityIdentifier("rss-download-feed-\(feed.id)")
  }
}

/// One of an open feed's episodes, a `List` row of its own. Its Remove swipe and row traits are
/// put on by `RSSDownloadsView`, outside `.equatable()`.
private struct RSSDownloadedEpisodeRow: View, Equatable {
  let feedID: Int64
  let episode: RSSDownloadedEpisode
  let isDetail: Bool

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.feedID == rhs.feedID && lhs.episode == rhs.episode && lhs.isDetail == rhs.isDetail
  }

  var body: some View {
    episodeRow(episode)
  }

  private func episodeRow(_ episode: RSSDownloadedEpisode) -> some View {
    DownloadedEpisodeLabel(
      title: RSSDownloadsViewPresentation.episodeTitle(episode.title),
      detail: detailText(for: episode),
      spokenDetail: detailText(for: episode, spoken: true),
      sizeText: DownloadsViewPresentation.episodeSize(bytes: episode.actualBytes), isDetail: isDetail
    )
    .padding(.vertical, isDetail ? WhirrSpacing.xxSmall : 0)
    .downloadedEpisodeRowBody()
  }

  private func detailText(for episode: RSSDownloadedEpisode, spoken: Bool = false) -> String {
    guard let status = statusText(for: episode) else {
      return RSSDownloadsViewPresentation.completedEpisodeDetail(
        rawTitle: episode.title, publishedAt: episode.publishedAt,
        durationSeconds: episode.durationSeconds, spoken: spoken)
    }
    guard spoken else {
      return RSSDownloadsViewPresentation.episodeDetail(rawTitle: episode.title, status: status)
    }
    return PodcastCopy.spokenTrailingNumbered(
      status, episodeNumber: NumberedEpisodeTitle(episode.title).number)
  }

  /// The transfer's state while it is not finished; `nil` once it is.
  private func statusText(for episode: RSSDownloadedEpisode) -> String? {
    switch episode.state {
    case .completed: return nil
    case .downloading: return "Downloading"
    case .pending where episode.holdReason == .waitingForWiFi: return "Waiting for Wi‑Fi"
    case .pausedAuth where episode.holdReason == .feedCredentials: return "Needs feed credentials"
    case .pausedAuth: return "Authorization required"
    case .paused: return "Paused"
    case .failed: return "Failed"
    case .interrupted: return "Waiting to retry"
    case .deleting: return "Removing…"
    case .pending: return "Waiting"
    }
  }
}
