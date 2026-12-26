import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The wide compact row: the full-width, artwork-led row of Downloads, Saved for Later, Home's
/// More lists and the Podcasts episode lists. Home's shelves use the tall `HomeCardView`.
///
/// Every list draws it `.plain`: a hairline-separated row on the page. `.card`, the
/// artwork-washed card, is kept for a single row that stands alone.
///
/// One type, so row, list-row chrome and editorial wash are not assembled per screen. An `rss:`
/// subject is only coloured when its request carries the feed's artwork source, so the subject
/// carries it and the card requests its own wash on appear.
///
/// Two flavours: item and podcast episode. The item flavour hands its row back through
/// `container` (inside a `Button`, or a `DisclosureGroup` label so the swipe stays on the label).
/// The chrome goes outside it so a swipe container cannot mask the fill.
struct WideCompactCard<Content: View>: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  /// The artwork square of the item flavour, shared with the cover request so one decoded
  /// variant serves every list.
  static var itemCoverSize: CGFloat { WhirrMetric.thumbnailCoverSize }

  private enum Chrome {
    case item
    case episode
    case featuredEpisode(summary: String?, onSelect: () -> Void)
    case accentedEpisode
    case plain

    /// Latest Episodes uses the palette for its show names even on an unfilled row.
    var usesWash: Bool {
      if case .plain = self { return false }
      return true
    }
  }

  private let subject: EditorialWashSubject
  private let provider: HomeWashProvider
  private let chrome: Chrome
  private let displaySize: CGFloat
  private let artworkRole: CoverImageView.Role
  /// Set only by callers that opt in to the offline dim; Downloads rows leave it nil, since every
  /// title there is on disk or on its way.
  private let offlineTitle: OfflineTitle?
  /// Handed the wash, or `nil` for a plain row, and whether the title is dimmed offline.
  private let content: (CoverWash?, Bool) -> Content

  @Environment(\.displayScale) private var displayScale
  @Environment(\.offlineAvailability) private var offlineAvailability

  private init(
    subject: EditorialWashSubject,
    provider: HomeWashProvider,
    chrome: Chrome,
    displaySize: CGFloat,
    artworkRole: CoverImageView.Role = .libraryThumbnail,
    offlineTitle: OfflineTitle?,
    content: @escaping (CoverWash?, Bool) -> Content
  ) {
    self.subject = subject
    self.provider = provider
    self.chrome = chrome
    self.displaySize = displaySize
    self.artworkRole = artworkRole
    self.offlineTitle = offlineTitle
    self.content = content
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("WideCompactCard")
    #endif
    let wash = chrome.usesWash ? provider.wash(for: subject) : nil
    chromed(content(wash, offlineAvailability.isUnplayable(offlineTitle)), wash: wash)
      .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
      .onAppear {
        guard chrome.usesWash else { return }
        provider.request(
          [subject], intent: .visible, displaySize: displaySize, displayScale: displayScale,
          artworkRole: artworkRole)
      }
  }

  @ViewBuilder
  private func chromed(_ view: Content, wash: CoverWash?) -> some View {
    switch chrome {
    case .item:
      view
        .editorialCardListRow(wash ?? .neutral, verticalInset: WhirrSpacing.small)
        .listRowSeparator(.hidden)
    case .featuredEpisode(let summary, let onSelect):
      // The Podcasts root uses a stack, so List row backgrounds have no effect here.
      VStack(alignment: .leading, spacing: WhirrSpacing.small) {
        view.padding(-PodcastEpisodeCardRowMetrics.contentPadding)
        if let summary {
          Text(summary)
            .font(WhirrTypeToken.subheadline.font)
            .foregroundStyle(WashInk.secondary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture(perform: onSelect)
        }
      }
      .frame(maxHeight: .infinity, alignment: .topLeading)
      .editorialCardSurface(wash ?? .neutral)
    case .episode:
      view.podcastEpisodeCardListRow(wash ?? .neutral)
    case .plain, .accentedEpisode:
      view.plainArtworkListRow()
    }
  }
}

extension WideCompactCard {
  /// The item flavour. `showsSeparator` is whether a plain row's hairline follows it (false for
  /// the last row of a group). The cover is the subject's own artwork at the card's cover size;
  /// `coverTitle` and `coverAuthor` feed the generated placeholder when there is none, and
  /// default to the row's title.
  init<Inline: View, Trailing: View>(
    item subject: EditorialWashSubject,
    provider: HomeWashProvider,
    coverClient: any ArtworkServing,
    title: String,
    subtitle: String?,
    metadata: String,
    accessibilityLabel: String,
    eyebrow: String? = nil,
    style: ArtworkLedRowStyle = .plain,
    showsSeparator: Bool = true,
    offlineTitle: OfflineTitle? = nil,
    coverTitle: String? = nil,
    coverAuthor: String? = nil,
    @ViewBuilder inlineContent: @escaping () -> Inline,
    @ViewBuilder trailingContent: @escaping () -> Trailing,
    bookZoomSource: BookZoomTransitionSource? = nil,
    @ViewBuilder container: @escaping (MediaItemSummaryRow<BookZoomTransitionCover, Inline, Trailing>) -> Content
  ) {
    let coverSize = Self.itemCoverSize
    self.init(
      subject: subject, provider: provider, chrome: style == .plain ? .plain : .item,
      displaySize: coverSize,
      offlineTitle: offlineTitle
    ) { wash, isDimmed in
      container(
        MediaItemSummaryRow(
          title: title,
          subtitle: subtitle,
          metadata: metadata,
          accessibilityLabel: OfflineAvailability.spokenLabel(
            accessibilityLabel, isUnplayable: isDimmed),
          coverSize: coverSize,
          wash: wash,
          eyebrow: eyebrow,
          style: style,
          showsSeparator: showsSeparator,
          cover: {
            BookZoomTransitionCover(
              cover: CoverImageView(
                itemID: subject.itemID, title: coverTitle ?? title, displaySize: coverSize,
                client: coverClient, source: subject.artworkSource, author: coverAuthor,
                // Fitted, as in Library's rows: a filled portrait ebook reads as square. The
                // transparent margin shows the card's wash.
                presentation: .fitTransparent, isDimmed: isDimmed,
                revision: subject.artworkRevision),
              source: bookZoomSource)
          },
          inlineContent: inlineContent,
          trailingContent: trailingContent))
    }
  }

  /// The podcast episode flavour, with the show's palette. The row selects and plays through its
  /// own controls; while `isSelecting` it hands both to the multiselect list. `downloadStatus`,
  /// progress (via `playback`) and `adActivity` are read in this card's body, so they redraw the
  /// card, not the list. `showsDate` is false under day headings; height is unchanged.
  ///
  /// `style: .plain` draws the row on the page with no wash; `showsSeparator` is then whether a
  /// hairline follows it, and is ignored by the card.
  init(
    episode: HomePodcastEpisode,
    provider: HomeWashProvider,
    coverClient: any ArtworkServing,
    downloadStatus: DownloadStatusStore,
    playback: PlaybackModel,
    isPlaying: Bool,
    isSelecting: Bool = false,
    showsDate: Bool = true,
    dimsWhenUnavailableOffline: Bool = false,
    style: ArtworkLedRowStyle = .plain,
    isFeatured: Bool = false,
    isRoomy: Bool = false,
    accentsShowName: Bool = false,
    showsSeparator: Bool = true,
    onSelect: @escaping () -> Void,
    onPlay: @escaping () -> Void,
    adActivity: AdSkipActivityModel? = nil
  ) where Content == PodcastEpisodeCardRow<CoverImageView> {
    // Resolved here, not as the default value: in Swift 5 mode a default argument is evaluated
    // nonisolated, and `shared` is main-actor isolated.
    let adActivity = adActivity ?? .shared
    // Both Latest layouts share Home’s palette source. The smaller thumbnail cannot
    // supply a palette on a cold start. Only the drawn size differs between the rows.
    let coverSize: CGFloat = isFeatured ? 80 : (isRoomy ? 64 : PodcastEpisodeCardRowMetrics.coverSize)
    let usesCardSource = isFeatured || accentsShowName
    let requestSize = usesCardSource ? HomeView.cardCoverSize : coverSize
    let role: CoverImageView.Role = usesCardSource ? .homeCard : .libraryThumbnail
    let chrome: Chrome
    if isFeatured {
      let summary = episode.synopsisLine ?? FeedHTML.line(episode.subtitle)
      chrome = .featuredEpisode(summary: summary == episode.title ? nil : summary, onSelect: onSelect)
    } else if accentsShowName && style == .plain {
      chrome = .accentedEpisode
    } else {
      chrome = style == .plain ? .plain : .episode
    }
    self.init(
      subject: episode.washSubject, provider: provider,
      chrome: chrome,
      displaySize: requestSize, artworkRole: role,
      offlineTitle: dimsWhenUnavailableOffline
        ? OfflineTitle(itemID: episode.itemID, episodeID: episode.episodeID) : nil
    ) { wash, isDimmed in
      let presentation = HomePodcastEpisodePresentation(
        episode: episode,
        progressSeconds: playback.listPositionSeconds(
          itemID: episode.itemID, episodeID: episode.episodeID,
          persisted: episode.progressSeconds),
        playbackRate: playback.effectiveRate(for: episode.itemID))
      return PodcastEpisodeCardRow(
        title: presentation.title,
        showTitle: presentation.showTitle,
        dateText: showsDate ? presentation.dateText : nil,
        durationText: presentation.durationText,
        accessibilityLabel: OfflineAvailability.spokenLabel(
          presentation.accessibilityLabel, isUnplayable: isDimmed),
        coverSize: coverSize,
        wash: wash,
        isPlaying: isPlaying,
        isFeatured: isFeatured,
        isRoomy: isRoomy,
        isSelecting: isSelecting,
        progressText: presentation.startedTimeText,
        progressFraction: presentation.listening.progressFraction,
        downloadedLabel: downloadStatus.presence(for: episode.itemID, episodeID: episode.episodeID)
          == .completed ? ItemDownloadCopy.completed : nil,
        isCheckingForAds: adActivity.isAnalysing(itemID: episode.itemID, episodeID: episode.episodeID),
        style: style,
        showsSeparator: showsSeparator,
        cover: {
          CoverImageView(
            itemID: episode.itemID, title: episode.showTitle, displaySize: requestSize,
            client: coverClient, source: episode.providerArtworkSource, role: role,
            isDimmed: isDimmed, revision: episode.artworkRevision)
        },
        onSelect: onSelect,
        onPlay: onPlay)
    }
  }
}

/// Keeps `WideCompactCard`'s public row generic stable while attaching the transition source to
/// the artwork itself. App-only, and a no-op when zoom is disabled.
struct BookZoomTransitionCover: View {
  let cover: CoverImageView
  let source: BookZoomTransitionSource?

  var body: some View {
    cover.bookZoomTransitionSource(source)
  }
}
