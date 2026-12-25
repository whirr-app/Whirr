import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI
import SyncEngine

/// One row of the Downloads screen's "Downloading" section: a book or an episode, with its cover,
/// the detail line (bytes, speed, time left), why the app downloaded it, a pause or resume
/// control, and cancel from a swipe or the row's menu. Its data is the shell's one
/// `DownloadActivityModel` row, so a row rebuilt by a scroll opens no observation.
struct DownloadingItemRow: View {
  let row: DownloadActivityRow
  /// The listener's hand intents, wrapped by the decline wrappers, so cancelling an Up Next or
  /// Smart List download keeps it cancelled.
  let downloadIntents: any DownloadIntents
  let washProvider: HomeWashProvider
  let coverClient: any ArtworkServing

  @State private var actionErrorMessage: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let entry = row.entry
    let action = DownloadsInProgressPresentation.primaryAction(for: entry.status)
    let detail = DownloadsInProgressPresentation.detail(for: row)
    let label = DownloadsInProgressPresentation.accessibilityLabel(for: row)

    // The completed rows' row, so both sections read as one list. The cover carries no revision:
    // Home's projection, which the other rows read theirs from, leaves in-progress items out.
    // The hairline is drawn under the whole row, not the summary, so it runs past the control.
    WideCompactCard(
      item: washSubject,
      provider: washProvider,
      coverClient: coverClient,
      title: entry.title,
      subtitle: nil,
      metadata: detail,
      accessibilityLabel: label,
      eyebrow: entry.subtitle,
      showsSeparator: false,
      coverTitle: entry.kind == .episode ? entry.subtitle : nil,
      coverAuthor: entry.kind == .audiobook ? entry.subtitle : nil,
      inlineContent: { EmptyView() },
      trailingContent: { trailing }
    ) { summaryRow in
      HStack(spacing: WhirrSpacing.small) {
        summaryRow
        if let action {
          Button {
            Task { await perform(action.control) }
          } label: {
            Image(systemName: action.systemImage)
              .font(.title2)
              .frame(minWidth: WhirrMetric.minimumTouchTarget, minHeight: WhirrMetric.minimumTouchTarget)
              .contentShape(.rect)
          }
          .buttonStyle(.plain)
          .foregroundStyle(WhirrColorToken.accent.color)
          .disabled(entry.status == .deleting)
          .accessibilityLabel(action.label)
        }
      }
      .plainRowSeparator(isShown: true)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(label)
      .swipeActions(edge: .trailing, allowsFullSwipe: false) {
        Button(DownloadsInProgressPresentation.cancelLabel, role: .destructive) {
          Task { await perform(.cancel) }
        }
        .tint(.red)
      }
      .contextMenu {
        if let action {
          Button(action.label, systemImage: action.systemImage) {
            Task { await perform(action.control) }
          }
        }
        Button(DownloadsInProgressPresentation.cancelLabel, systemImage: "xmark.circle", role: .destructive) {
          Task { await perform(.cancel) }
        }
      }
      .accessibilityAction(named: DownloadsInProgressPresentation.cancelLabel) {
        Task { await perform(.cancel) }
      }
    }
    .accessibilityIdentifier("downloads.downloading.\(entry.id)")
  }

  @ViewBuilder
  private var trailing: some View {
    switch DownloadsInProgressPresentation.progressBar(for: row) {
    case .determinate(let fraction):
      ProgressView(value: fraction)
        .tint(WhirrColorToken.accent.color)
        // The same easing as the ring on item detail, so the two never disagree mid-download.
        .animation(DownloadProgressRing.progressAnimation(reduceMotion: reduceMotion), value: fraction)
        .accessibilityHidden(true)
    case .indeterminate:
      ProgressView()
        .progressViewStyle(.linear)
        .tint(WhirrColorToken.accent.color)
        .accessibilityHidden(true)
    case nil:
      EmptyView()
    }
    if let line = DownloadsInProgressPresentation.reasonLine(for: row) {
      reasonLineText(line)
        .font(WhirrTypeToken.caption2.font.monospacedDigit())
        .foregroundStyle(WashInk.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
    }
    if let failureReason = DownloadsInProgressPresentation.failureReason(for: row) {
      Text(failureReason)
        .font(WhirrTypeToken.caption2.font)
        .foregroundStyle(WashInk.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityHidden(true)
    }
    if let actionErrorMessage {
      Text(actionErrorMessage)
        .font(WhirrTypeToken.caption2.font)
        .foregroundStyle(WashInk.destructive)
    }
  }

  /// The reason in the accent, so it stays findable without a capsule; the pace in the line's
  /// secondary ink.
  private func reasonLineText(_ line: DownloadsInProgressPresentation.ReasonLine) -> Text {
    var text = AttributedString()
    if let reason = line.reason {
      var styled = AttributedString(reason)
      styled.foregroundColor = WhirrColorToken.accent.color
      styled.font = WhirrTypeToken.caption2.font.weight(.semibold)
      text += styled
      if line.progress != nil { text += AttributedString(" · ") }
    }
    if let progress = line.progress { text += AttributedString(progress) }
    return Text(text)
  }

  /// A native episode's cover is its own image, else its show's, keyed by the feed; a server item's
  /// is resolved from its id.
  private var washSubject: EditorialWashSubject {
    let entry = row.entry
    let source = makeEpisodeArtworkSource(
      itemID: entry.itemID, episodeArtworkURL: entry.artworkURL,
      artworkFeedURL: entry.artworkFeedURL)
    return EditorialWashSubject(
      itemID: entry.itemID, artworkSource: source, artworkRevision: .unversioned)
  }

  private func perform(_ control: DownloadActivityControl) async {
    do {
      try await downloadIntents.perform(control, on: row.entry)
      actionErrorMessage = nil
    } catch {
      actionErrorMessage = ItemDownloadCopy.actionFailed(Self.copyAction(control), error: error)
    }
  }

  private static func copyAction(_ control: DownloadActivityControl) -> ItemDownloadCopy.Action {
    switch control {
    case .pause: .pause
    case .resume: .resume
    case .cancel: .remove
    }
  }
}
