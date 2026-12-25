import ABSApi
import AppModel
import DesignSystem
import SwiftUI

/// Each host owns a separate presentation and zoom namespace. Attach the modal to the
/// scroll container, so scrolling the originating row off screen cannot dismiss detail.
struct PodcastDirectoryHost<Content: View>: View {
  let model: AddFeedModel
  let artworkClient: any ArtworkServing
  let paletteService: CoverPaletteService
  /// Opens a followed show by its item ID. Without it a followed page offers no way onward.
  var openShow: ((String) -> Void)? = nil
  @ViewBuilder let content: (PodcastDirectorySections) -> Content
  @State private var presentedDetail: DirectoryPodcastDisplay?
  @Namespace private var detailZoom
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The window's, not the sheet's: see `EnvironmentValues.windowHorizontalSizeClass`.
  @Environment(\.windowHorizontalSizeClass) private var windowHorizontalSizeClass

  private var usesDetailZoom: Bool {
    DirectoryPodcastDetailTransitionPolicy.usesZoom(reduceMotion: reduceMotion)
  }

  var body: some View {
    ScrollViewReader { proxy in
      content(
        PodcastDirectorySections(
          model: model, artworkClient: artworkClient,
          presentedDetail: $presentedDetail, detailZoom: detailZoom, usesDetailZoom: usesDetailZoom,
          jump: { proxy.scrollTo(PodcastDirectorySections.episodeAnchor, anchor: .top) },
          scrollTo: { proxy.scrollTo($0, anchor: .top) }))
    }
    .fullScreenCover(item: detailBinding(for: .fullScreen), onDismiss: closeDetail) {
      detailPage(for: $0)
    }
    .sheet(item: detailBinding(for: .pageSheet), onDismiss: closeDetail) {
      detailPage(for: $0)
        .adaptiveSheetPresentation(role: .page)
    }
  }

  /// One presented result drives whichever container suits the window, so a size-class change
  /// can't leave two presentations competing for it.
  private func detailBinding(
    for container: DirectoryPodcastDetailTransitionPolicy.Container
  ) -> Binding<DirectoryPodcastDisplay?> {
    Binding(
      get: {
        DirectoryPodcastDetailTransitionPolicy.container(for: windowHorizontalSizeClass)
          == container ? presentedDetail : nil
      },
      set: { presentedDetail = $0 }
    )
  }

  private func detailPage(for result: DirectoryPodcastDisplay) -> some View {
    DirectoryPodcastDetailView(
      model: model, feedURL: result.feedURL, artworkClient: artworkClient,
      paletteService: paletteService,
      onOpenShow: openShow.map { openShow in
        { itemID in
          presentedDetail = nil
          openShow(itemID)
        }
      }
    )
    .directoryDetailZoomDestination(id: result.feedURL, in: detailZoom, isEnabled: usesDetailZoom)
  }

  /// Runs when either container dismisses. A size-class change also dismisses one container while
  /// the other takes over the same result, so only a real dismissal (the result cleared) may
  /// cancel the load; otherwise the new container would be left waiting on a cancelled preview.
  private func closeDetail() {
    guard presentedDetail == nil else { return }
    model.closeDirectoryDetail()
  }
}

struct PodcastDirectorySections: View {
  static let episodeAnchor = "podcast.directory.episodes"
  let model: AddFeedModel
  let artworkClient: any ArtworkServing
  @Binding var presentedDetail: DirectoryPodcastDisplay?
  let detailZoom: Namespace.ID
  let usesDetailZoom: Bool
  let jump: () -> Void
  /// Scrolls the host's list to any row id, for a list that lays the directory out itself.
  var scrollTo: (String) -> Void = { _ in }

  @ViewBuilder var body: some View {
    if let genre = model.directoryGenre {
      Button("Clear " + genre) { model.clearQuery() }.disabled(model.isCommitting)
    }
    if let failure = model.directoryFailure {
      Section {
        Text(AddFeedSheetPresentation.directorySearchMessage(for: failure))
        Button("Retry") { model.retryDiscovery() }
          .disabled(model.directoryFollowingURL != nil)
      } header: {
        Text(failedGroups)
      }
    }
    if !model.directoryResults.isEmpty && !model.directoryEpisodeResults.isEmpty {
      Button("Jump to Episodes", action: jump)
    }
    directorySection
  }

  private var failedGroups: String {
    if case .failed = model.directoryPhase {
      if case .failed = model.directoryEpisodePhase { return "Shows and episodes" }
      return "Shows"
    }
    return "Episodes"
  }

  /// Shows first, then episodes, each headed as a group. A genre browse settles on its show group
  /// alone; a typed query sends both.
  @ViewBuilder
  private var directorySection: some View {
    let shows = model.directoryResults
    let episodes = model.directoryEpisodeResults
    if model.isSearchingDirectory {
      Section { statusRow(AddFeedSheetPresentation.directorySearchingLabel) }
    }
    if model.isDirectorySearchEmpty {
      Section {
        ContentUnavailableView(
          AddFeedSheetPresentation.directoryEmptyTitle, systemImage: "magnifyingglass")
      }
    } else if shows.isEmpty == false || episodes.isEmpty == false {
      if shows.isEmpty == false {
        Section {
          ForEach(shows) { result in
            directoryRow(result)
          }
        } header: {
          Text(model.directoryShowsTitle)
        }
      }
      if episodes.isEmpty == false {
        Section {
          ForEach(episodes) { episode in
            directoryEpisodeRow(episode)
          }
        } header: {
          Text(AddFeedSheetPresentation.directoryEpisodesSectionTitle)
        }
        .id(Self.episodeAnchor)
      }
    }
  }

  private func statusRow(_ label: String) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      ProgressView()
      Text(label).foregroundStyle(WhirrColorToken.textSecondary.color)
    }
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
  }

  private func directoryRow(_ result: DirectoryPodcastDisplay) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      HStack(spacing: WhirrSpacing.small) {
        // Plain style keeps this and the follow control as two independent hit areas in the row.
        Button {
          presentedDetail = model.directoryPreview(for: result)
        } label: {
          HStack(spacing: WhirrSpacing.small) {
            directoryArtwork(
              title: result.title, feedURL: result.feedURL, artworkURL: result.artworkURL)
            VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
              Text(result.title).font(.headline)
              if let author = result.author {
                Text(author).font(.subheadline)
                  .foregroundStyle(WhirrColorToken.textSecondary.color)
              }
              if let metadata = result.metadataText {
                Text(metadata)
                  .font(.caption)
                  .foregroundStyle(WhirrColorToken.textSecondary.color)
              }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(AddFeedSheetPresentation.detailRowAccessibilityHint)
        .directoryDetailZoomSource(id: result.feedURL, in: detailZoom, isEnabled: usesDetailZoom)
        directoryFollowControl(result)
      }
      if let error = model.directoryFollowErrors[result.feedURL] {
        Label(
          AddFeedSheetPresentation.directoryFollowMessage(for: error),
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.caption)
        .foregroundStyle(.red)
      }
    }
  }

  /// An episode row opens its show's preview, naming the episode, and offers no follow of its own:
  /// Follow happens on the show's page. It carries no zoom source, since a show row for
  /// the same feed may already own that source id.
  private func directoryEpisodeRow(_ episode: DirectoryPodcastEpisodeDisplay) -> some View {
    Button {
      presentedDetail = model.directoryPreview(for: episode)
    } label: {
      HStack(spacing: WhirrSpacing.small) {
        directoryArtwork(
          title: episode.showTitle, feedURL: episode.feedURL, artworkURL: episode.artworkURL)
        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          Text(episode.title).font(.headline)
          Text(episode.showTitle).font(.subheadline)
            .foregroundStyle(WhirrColorToken.textSecondary.color)
          if let metadata = episode.metadataText {
            Text(metadata)
              .font(.caption)
              .foregroundStyle(WhirrColorToken.textSecondary.color)
          }
        }
        .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint(AddFeedSheetPresentation.detailRowAccessibilityHint)
  }

  /// Follow, in-flight and followed share one fixed square, so the row's text never reflows as a
  /// follow progresses.
  @ViewBuilder
  func directoryFollowControl(_ result: DirectoryPodcastDisplay) -> some View {
    let side = WhirrMetric.minimumTouchTarget
    if model.isDirectoryResultFollowed(result.feedURL) {
      Image(systemName: "checkmark.circle.fill")
        .font(.title2)
        .foregroundStyle(WhirrColorToken.accent.color)
        .frame(width: side, height: side)
        .accessibilityLabel(
          AddFeedSheetPresentation.followingAccessibilityLabel(title: result.title))
    } else if model.directoryFollowingURL == result.feedURL {
      ProgressView()
        .frame(width: side, height: side)
        .accessibilityLabel(AddFeedSheetPresentation.followingLabel)
    } else {
      Button {
        Task { await model.followDirectoryResult(feedURL: result.feedURL) }
      } label: {
        Image(systemName: "plus.circle")
          .font(.title2)
          .frame(width: side, height: side)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .disabled(model.directoryFollowingURL != nil)
      .accessibilityLabel(AddFeedSheetPresentation.followAccessibilityLabel(title: result.title))
    }
  }

  @ViewBuilder
  func directoryArtwork(
    title: String, feedURL: URL, artworkURL: URL?,
    size: CGFloat = WhirrMetric.thumbnailCoverSize
  ) -> some View {
    if let artworkURL,
      let source = RSSArtworkSource(
        feedIdentity: "directory:\(feedURL.absoluteString)", artworkURL: artworkURL)
    {
      CoverImageView(
        itemID: feedURL.absoluteString,
        title: title,
        displaySize: size,
        client: artworkClient,
        source: .rss(source),
        revision: .unversioned
      )
      .frame(width: size, height: size)
    } else {
      RoundedRectangle(cornerRadius: WhirrSpacing.xSmall, style: .continuous)
        .fill(WhirrColorToken.groupedSurface.color)
        .overlay { Image(systemName: "antenna.radiowaves.left.and.right") }
        .frame(width: size, height: size)
    }
  }
}

struct PodcastDiscoveryIdle: View {
  let model: AddFeedModel
  let onBrowse: () -> Void

  var body: some View {
    Section {
      Text(AddFeedSheetPresentation.directoryDisclosure)
        .font(.footnote)
        .foregroundStyle(WhirrColorToken.textSecondary.color)
      genreChips
    }
    .listRowBackground(Color.clear)
  }

  @Environment(\.dynamicTypeSize) private var typeSize

  private var genreChips: some View {
    let minimum: CGFloat = typeSize.isAccessibilitySize ? 300 : 138
    return LazyVGrid(
      columns: [GridItem(.adaptive(minimum: minimum), spacing: WhirrSpacing.small)], spacing: WhirrSpacing.small
    ) {
      ForEach(AddFeedModel.browseGenres, id: \.self) { genre in
        Button {
          onBrowse()
          model.startGenre(genre)
        } label: {
          Text(genre)
            .font(.subheadline.weight(.medium))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
            .background(.quaternary, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(AddFeedSheetPresentation.genrePickerLabel)
  }
}
