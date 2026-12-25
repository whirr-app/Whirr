import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// What a List row says about each show. A followed show's local episode list is complete, so
/// its row states totals. A recent-only show's (an Audiobookshelf show's) usually is not, so its
/// row names only recent unplayed releases, and says nothing when there are none.
struct PodcastLibraryActivity {
  /// Nil until the first counts arrive.
  let counts: [String: NativePodcastShowsSnapshot.Activity]?
  let needsAttention: (String) -> Bool
  var isRecentOnly: (String) -> Bool = { _ in false }
  var recentCount: (String) -> Int? = { _ in nil }

  func isVisible(_ id: String, hideCaughtUp: Bool, editing: Bool) -> Bool {
    // Reorder writes the entire permutation, including any normally hidden shows.
    editing || !hideCaughtUp || counts?[id] != .known(unplayed: 0, inProgress: 0) || needsAttention(id)
  }

  func label(_ id: String) -> String? {
    if needsAttention(id) { return PodcastShowRecoveryPresentation.title }
    if isRecentOnly(id) { return Self.recentLabel(recentCount(id)) }
    switch counts?[id] {
    case nil, .unconfirmed: return nil
    case .known(0, 0): return "Caught up"
    case .known(0, let started): return "\(started) in progress"
    case .known(let count, 0): return "\(count) unplayed"
    case .known(let count, let started): return "\(count) unplayed, \(started) in progress"
    }
  }

  private static func recentLabel(_ count: Int?) -> String? {
    guard let count, count > 0 else { return nil }
    return count == 1 ? "1 new episode" : "\(count) new episodes"
  }
}

struct PodcastLibraryShowRow: View {
  let show: ItemSummary
  let coverClient: any ArtworkServing
  /// Nil draws no status line.
  let status: String?
  /// A show that needs fixing keeps its status in primary text; counts sit with the author.
  var needsAttention = false
  /// Drawn on the cover where the list mixes sources, as a tile's is; decorative, so spoken here.
  var sourceMark: PodcastsViewPresentation.ShowTileSourceMark?
  let onSelect: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  private var title: String { show.title.isEmpty ? "Untitled podcast" : show.title }
  private var author: String? { PodcastsViewPresentation.showTileAuthor(show.author) }
  var spokenLabel: String {
    [title, author, sourceMark?.accessibilityLabel, status].compactMap { $0 }.joined(separator: ", ")
  }

  var body: some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: WhirrSpacing.small))
      : AnyLayout(HStackLayout(alignment: .top, spacing: WhirrSpacing.small))
    Button(action: onSelect) {
      layout {
        CoverImageView(
          itemID: show.serverItemId, title: title, displaySize: 68, client: coverClient,
          source: show.providerArtworkSource, role: .homeCard,
          artworkMarks: CoverArtworkMarks(sourceSymbol: sourceMark?.symbolName),
          revision: show.artworkRevision
        )
        .frame(width: 68, height: 68)
        .clipShape(RoundedRectangle(cornerRadius: 8))

        VStack(alignment: .leading, spacing: WhirrSpacing.xxSmall) {
          Text(title)
            .font(.headline)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
          if let author {
            Text(author)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
          }
          if let status {
            Text(status)
              .font(.footnote)
              .foregroundStyle(needsAttention ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
              .monospacedDigit()
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spokenLabel)
    .accessibilityHint(PodcastShowsViewPresentation.tileAccessibilityHint)
  }
}
