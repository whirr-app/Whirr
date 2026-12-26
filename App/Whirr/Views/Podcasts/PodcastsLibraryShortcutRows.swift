import AppModel
import DesignSystem
import SwiftUI

/// The rows at the top of the podcasts-only Library tab, ahead of the followed-shows grid:
/// the screens that were tabs before Downloads moved down a level. Pure data so the tests pin
/// titles, symbols and destinations without drawing.
enum PodcastsLibraryShortcutPresentation {
  struct Row: Equatable, Identifiable {
    let title: String
    let systemImage: String
    let route: NavigationModel.Route
    var id: String { title }
  }

  static func fitsAcross(_ width: CGFloat, _ count: Int, _ minimum: CGFloat) -> Bool {
    let columns = CGFloat(count)
    return columns * minimum + (columns - 1) * WhirrSpacing.small <= width
  }

  static let rows: [Row] = [
    Row(
      title: "Downloads", systemImage: "arrow.down.circle",
      route: .homeMore(section: .downloaded, filter: .all)),
    Row(
      title: "Saved for Later", systemImage: "bookmark",
      route: .homeMore(section: .savedForLater, filter: .all)),
    Row(title: "Recently Finished", systemImage: "checkmark.circle", route: .podcastRecentlyFinished),
  ]

  static let showsHeadingTitle = PodcastsViewPresentation.showsSectionTitle

  /// The count beside the Your Shows heading, from the same collection the grid draws. Nil with
  /// no follows: the grid's own empty state says so, and "0 shows" above it would say it twice.
  static func showsCountLabel(_ count: Int) -> String? {
    switch count {
    case ..<1: nil
    case 1: "1 show"
    default: "\(count) shows"
    }
  }
}

/// The Your Shows heading between the shortcut rows and the grid: every followed show is below
/// it, so the count is the whole collection, never a preview's.
struct PodcastsLibraryShowsHeading: View {
  let countLabel: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: WhirrSpacing.small) {
      Text(PodcastsLibraryShortcutPresentation.showsHeadingTitle)
        .font(WhirrTypeToken.display.font)
        .foregroundStyle(.primary)
      Spacer(minLength: WhirrSpacing.small)
      Text(countLabel)
        .font(.subheadline)
        .monospacedDigit()
        .foregroundStyle(.secondary)
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.top, WhirrSpacing.medium)
    .padding(.bottom, WhirrSpacing.small)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("library.showsHeading")
  }
}

/// Navigation rows in the style of the Podcasts root's "more" footer: a title, a chevron and a
/// full-width hit area. The grid's header slot pads by the page inset less `WhirrSpacing.medium`,
/// which the row carries itself.
struct PodcastsLibraryShortcutRows: View {
  let rows: [PodcastsLibraryShortcutPresentation.Row]
  let onOpen: (PodcastsLibraryShortcutPresentation.Row) -> Void

  @Environment(\.horizontalSizeClass) private var sizeClass
  @ScaledMetric(relativeTo: .body) private var minimumWidth: CGFloat = 224
  @State private var availableWidth: CGFloat = 0

  var body: some View {
    let across =
      sizeClass == .regular
      && PodcastsLibraryShortcutPresentation.fitsAcross(
        availableWidth, rows.count, minimumWidth)
    ViewThatFits(in: .horizontal) {
      if across { buttons(across: true) }
      buttons(across: false)
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      availableWidth = $0
    }
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.bottom, WhirrSpacing.small)
  }

  private func buttons(across: Bool) -> some View {
    let layout = across ? AnyLayout(HStackLayout(spacing: WhirrSpacing.small)) : AnyLayout(VStackLayout(spacing: 0))
    return layout {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
        if !across && index > 0 { Divider() }
        Button {
          onOpen(row)
        } label: {
          HStack(spacing: WhirrSpacing.small) {
            Image(systemName: row.systemImage)
              .foregroundStyle(.tint)
              .frame(width: WhirrSpacing.large)
              .accessibilityHidden(true)
            Text(row.title)
              .font(across ? .body.weight(.semibold) : .body)
              .foregroundStyle(.primary)
            Spacer(minLength: WhirrSpacing.small)
            Image(systemName: "chevron.right")
              .font(.footnote.weight(.semibold))
              .foregroundStyle(.secondary)
              .accessibilityHidden(true)
          }
          .frame(
            maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget, alignment: .leading
          )
          .padding(.horizontal, across ? WhirrSpacing.medium : 0)
          .frame(minHeight: across ? 56 : WhirrMetric.minimumTouchTarget)
          .background {
            if across { RoundedRectangle(cornerRadius: 12).fill(.fill.quaternary) }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.shortcut.\(row.title)")
      }
    }
  }
}
