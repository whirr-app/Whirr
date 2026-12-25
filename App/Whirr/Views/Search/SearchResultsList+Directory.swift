import AppModel
import DesignSystem
import SwiftUI

/// What the connected Search hands its results list for the Include Podcast Directory checkbox.
/// `host` carries the detail presentation and scroll proxy of the `PodcastDirectoryHost` that
/// wraps the whole list.
struct SearchDirectoryContent {
  let discovery: AddFeedModel
  let host: PodcastDirectorySections
  /// The plain term this query would send, already cleared of links (see
  /// `SearchViewPresentation.directoryTerm`).
  let term: String
  let filtersActive: Bool
  let onInclude: () -> Void
}

/// The library half's status rows, used in place of a whole-screen state while the checkbox shows.
struct SearchLibraryStatusContent {
  let status: SearchViewPresentation.LibraryStatus
  let onClearFilters: () -> Void
  let onRetry: () -> Void
}

/// The checkbox row, the library's status row, and the directory groups. Each directory piece is
/// its own view, so only it observes `AddFeedModel` and the results list's own body never does.
extension SearchResultsList {
  static let directoryAnchor = "search.podcast-directory"

  func directoryToggleRow(_ content: SearchDirectoryContent, hasLibraryRows: Bool) -> some View {
    SearchDirectoryToggleRow(content: content, hasLibraryRows: hasLibraryRows)
      .listRowInsets(
        EdgeInsets(
          top: WhirrSpacing.xSmall, leading: pageInset, bottom: WhirrSpacing.xSmall,
          trailing: pageInset)
      )
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }

  @ViewBuilder
  func libraryStatusRow(_ content: SearchLibraryStatusContent) -> some View {
    Group {
      switch content.status {
      case .searching:
        HStack(spacing: WhirrSpacing.small) {
          ProgressView()
          Text(SearchViewPresentation.searchingMessage)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      case .empty(let filtersActive):
        VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
          Text(SearchViewPresentation.noLibraryMatchesMessage)
            .foregroundStyle(.secondary)
          if filtersActive {
            Button(LibraryFilterCopy.clearFiltersLabel, action: content.onClearFilters)
              .accessibilityIdentifier(LibraryAccessibilityID.clearFiltersButton)
          }
        }
      case .unreachable:
        VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
          Text(SearchViewPresentation.serverUnreachableMessage)
            .foregroundStyle(.secondary)
          Button(SearchViewPresentation.retryLabel, action: content.onRetry)
        }
      }
    }
    .font(WhirrTypeToken.subheadline.font)
    .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget, alignment: .leading)
    .listRowInsets(
      EdgeInsets(
        top: WhirrSpacing.xSmall, leading: pageInset, bottom: WhirrSpacing.xSmall,
        trailing: pageInset)
    )
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
  }

  func directorySections(_ content: SearchDirectoryContent) -> some View {
    SearchDirectorySections(content: content, pageInset: pageInset)
  }

  static func sectionTitleRow(title: String, pageInset: CGFloat) -> some View {
    BrowseSectionHeaderView(title: title)
      .padding(.top, WhirrSpacing.medium)
      .padding(.bottom, WhirrSpacing.xSmall)
      .listRowInsets(EdgeInsets(top: 0, leading: pageInset, bottom: 0, trailing: pageInset))
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }
}

/// One tap anywhere on the row toggles. Ticking starts the directory search for this query alone;
/// unticking removes only the rows it added. Disabled while a Follow commits, since a clear then
/// would cancel it.
private struct SearchDirectoryToggleRow: View {
  let content: SearchDirectoryContent
  let hasLibraryRows: Bool

  private var discovery: AddFeedModel { content.discovery }
  private var isOn: Bool { discovery.directoryTerm == content.term }

  var body: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      Toggle(isOn: Binding(get: { isOn }, set: setIncluded)) {
        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          Text(SearchViewPresentation.includeDirectoryLabel)
            .font(.body.weight(.semibold))
          Text(
            isOn
              ? SearchViewPresentation.includedDirectoryDisclosure
              : SearchViewPresentation.includeDirectoryDisclosure
          )
          .font(.footnote)
          .foregroundStyle(.secondary)
        }
      }
      .toggleStyle(SearchDirectoryCheckboxStyle())
      .tint(AppChrome.brandTint)
      .disabled(discovery.isCommitting || discovery.isLoadingPreview)
      if isOn,
        SearchViewPresentation.showsDirectoryJump(
          hasLibraryRows: hasLibraryRows,
          hasDirectoryRows: discovery.directoryResults.isEmpty == false
            || discovery.directoryEpisodeResults.isEmpty == false)
      {
        Button {
          content.host.scrollTo(SearchResultsList.directoryAnchor)
        } label: {
          Label(SearchViewPresentation.jumpToDirectoryLabel, systemImage: "arrow.down")
            .font(.subheadline)
            .frame(minHeight: WhirrMetric.minimumTouchTarget)
        }
        .buttonStyle(.borderless)
      }
    }
    .onChange(of: discovery.isSearchingDirectory) { wasSearching, isSearching in
      guard wasSearching, isSearching == false, isOn else { return }
      AccessibilityNotification.Announcement(SearchViewPresentation.directoryResultsAnnouncement)
        .post()
    }
  }

  private func setIncluded(_ included: Bool) {
    guard discovery.isCommitting == false else { return }
    if included {
      content.onInclude()
      discovery.startSubmission(content.term)
    } else {
      discovery.clearQuery()
    }
  }
}

/// A rounded-square checkmark over the whole row, keeping the toggle's own accessibility value.
private struct SearchDirectoryCheckboxStyle: ToggleStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: WhirrSpacing.small) {
        Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
          .font(.title3)
          .foregroundStyle(configuration.isOn ? WhirrColorToken.accent.color : .secondary)
          .accessibilityHidden(true)
        configuration.label
          .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }
      .frame(minHeight: WhirrMetric.minimumTouchTarget)
      .contentShape(.rect)
      .opacity(isEnabled ? 1 : 0.5)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(configuration.isOn ? Text("On") : Text("Off"))
  }
}

/// Apple's shows, then its episodes, after the library's own sections. Two rows each until Show
/// all, taken from the page already returned.
private struct SearchDirectorySections: View {
  let content: SearchDirectoryContent
  let pageInset: CGFloat
  @State private var expandedTerm: (shows: String?, episodes: String?) = (nil, nil)

  private var discovery: AddFeedModel { content.discovery }
  private var isOn: Bool { discovery.directoryTerm == content.term }

  var body: some View {
    if isOn {
      showsSection
      episodesSection
    }
  }

  @ViewBuilder
  private var showsSection: some View {
    let shown = SearchViewPresentation.directoryRows(
      discovery.directoryResults, isExpanded: expandedTerm.shows == content.term)
    Section {
      SearchResultsList.sectionTitleRow(
        title: SearchViewPresentation.directoryShowsTitle, pageInset: pageInset
      )
      .id(SearchResultsList.directoryAnchor)
      if content.filtersActive {
        noteRow(SearchViewPresentation.directoryFiltersNote)
      }
      if discovery.isSearchingDirectory {
        statusRow
      }
      if let failure = discovery.directoryFailure {
        failureRow(failure)
      }
      if discovery.isDirectorySearchEmpty {
        noteRow(SearchViewPresentation.noDirectoryMatchesMessage)
      }
      ForEach(shown.rows) { result in
        showRow(result)
      }
      if shown.hasMore {
        showAllRow(SearchViewPresentation.showAllDirectoryShowsLabel) {
          expandedTerm.shows = content.term
        }
      }
    }
  }

  @ViewBuilder
  private var episodesSection: some View {
    let shown = SearchViewPresentation.directoryRows(
      discovery.directoryEpisodeResults, isExpanded: expandedTerm.episodes == content.term)
    if shown.rows.isEmpty == false {
      Section {
        SearchResultsList.sectionTitleRow(
          title: SearchViewPresentation.directoryEpisodesTitle, pageInset: pageInset)
        ForEach(shown.rows) { episode in
          episodeRow(episode)
        }
        if shown.hasMore {
          showAllRow(SearchViewPresentation.showAllDirectoryEpisodesLabel) {
            expandedTerm.episodes = content.term
          }
        }
      }
    }
  }

  private var statusRow: some View {
    HStack(spacing: WhirrSpacing.small) {
      ProgressView()
      Text(AddFeedSheetPresentation.directorySearchingLabel)
        .foregroundStyle(.secondary)
    }
    .font(WhirrTypeToken.subheadline.font)
    .frame(minHeight: WhirrMetric.minimumTouchTarget)
    .accessibilityElement(children: .combine)
    .modifier(SearchDirectoryRowChrome(pageInset: pageInset))
  }

  private func noteRow(_ text: String) -> some View {
    Text(text)
      .font(.footnote)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(SearchDirectoryRowChrome(pageInset: pageInset))
  }

  private func failureRow(_ failure: AddFeedError) -> some View {
    let showsFailed: Bool = if case .failed = discovery.directoryPhase { true } else { false }
    let episodesFailed: Bool = if case .failed = discovery.directoryEpisodePhase { true } else { false }
    return VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      Text(
        SearchViewPresentation.failedDirectoryGroups(
          showsFailed: showsFailed, episodesFailed: episodesFailed)
      )
      .font(WhirrTypeToken.subheadline.font.weight(.semibold))
      Text(AddFeedSheetPresentation.directorySearchMessage(for: failure))
        .font(.footnote)
        .foregroundStyle(.secondary)
      Button(SearchViewPresentation.retryLabel) { discovery.retryDiscovery() }
        .disabled(discovery.isCommitting)
        .frame(minHeight: WhirrMetric.minimumTouchTarget)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .modifier(SearchDirectoryRowChrome(pageInset: pageInset))
  }

  private func showAllRow(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(WhirrTypeToken.subheadline.font)
        .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .foregroundStyle(.secondary)
    .modifier(SearchDirectoryRowChrome(pageInset: pageInset))
  }

  private func showRow(_ result: DirectoryPodcastDisplay) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
      HStack(spacing: WhirrSpacing.small) {
        Button {
          content.host.presentedDetail = discovery.directoryPreview(for: result)
        } label: {
          SearchResultCard(
            lines: SearchCardLines(
              title: result.title, series: nil,
              contributorCandidates: [result.author, result.metadataText].compactMap { $0 }),
            cover: {
              content.host.directoryArtwork(
                title: result.title, feedURL: result.feedURL, artworkURL: result.artworkURL,
                size: SearchViewPresentation.cardCoverSize)
            },
            accessory: { EmptyView() }
          )
          .padding(.vertical, SearchResultsList.rowVerticalPadding)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(AddFeedSheetPresentation.detailRowAccessibilityHint)
        .directoryDetailZoomSource(
          id: result.feedURL, in: content.host.detailZoom, isEnabled: content.host.usesDetailZoom)
        content.host.directoryFollowControl(result)
      }
      if let error = discovery.directoryFollowErrors[result.feedURL] {
        Label(
          AddFeedSheetPresentation.directoryFollowMessage(for: error),
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.caption)
        .foregroundStyle(.red)
      }
    }
    .plainArtworkListRow(horizontalInset: pageInset)
  }

  /// Opens the episode's show preview; Follow happens there.
  private func episodeRow(_ episode: DirectoryPodcastEpisodeDisplay) -> some View {
    Button {
      content.host.presentedDetail = discovery.directoryPreview(for: episode)
    } label: {
      SearchResultCard(
        lines: SearchCardLines(
          title: episode.title, series: nil,
          contributorCandidates: [episode.showTitle, episode.metadataText].compactMap { $0 }),
        cover: {
          content.host.directoryArtwork(
            title: episode.showTitle, feedURL: episode.feedURL, artworkURL: episode.artworkURL,
            size: SearchViewPresentation.cardCoverSize)
        },
        accessory: { EmptyView() }
      )
      .padding(.vertical, SearchResultsList.rowVerticalPadding)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityHint(AddFeedSheetPresentation.detailRowAccessibilityHint)
    .plainArtworkListRow(horizontalInset: pageInset)
  }
}

private struct SearchDirectoryRowChrome: ViewModifier {
  let pageInset: CGFloat

  func body(content: Content) -> some View {
    content
      .listRowInsets(
        EdgeInsets(
          top: WhirrSpacing.xSmall, leading: pageInset, bottom: WhirrSpacing.xSmall,
          trailing: pageInset)
      )
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
  }
}
