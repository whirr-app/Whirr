import AppModel
import DesignSystem
import Persistence
import SwiftUI

struct ItemDetailDownloadBubbleView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let model: ItemDownloadModel
  let category: ItemMediaCategory
  let hasReadableEbook: Bool
  @State private var isConfirmingRemove = false
  @State private var isExplainingFailure = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  // MARK: - Download bubble

  /// The trailing nav-bar download bubble: a plain `ToolbarItem`. iOS 26 gives every toolbar
  /// button Liquid Glass and the native morph transition on push/pop, so there is no custom glass
  /// surface to police against `GlassEffectPolicy`. Which branch renders, and what a tap does, is
  /// decided by
  /// `ItemDetailDownloadBubblePresentation.tapBehavior(for:status:formatStatus:category:hasReadableEbook:)`;
  /// this view only switches over that result.
  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ItemDetailDownloadBubbleView")
    #endif
    // On the whole control rather than one branch: completing a pair swaps the menu for the
    // removal button, and the tip must still see that completion to retire.
    control
      .switchFormatsTip(isPartialPair: partialPair != nil, formats: model.formatStatus)
  }

  /// The resting partial-pair control, or nil in every other state.
  private var partialPair: ItemDetailDownloadBubblePresentation.PartialPair? {
    ItemDetailDownloadBubblePresentation.partialPair(
      for: ItemDetailViewPresentation.controlKind(for: model.status),
      options: ItemDetailDownloadBubblePresentation.downloadOptions(
        for: model.status, formatStatus: model.formatStatus, category: category,
        hasReadableEbook: hasReadableEbook))
  }

  @ViewBuilder
  private var control: some View {
    let kind = ItemDetailViewPresentation.controlKind(for: model.status)
    let formatOptions = ItemDetailDownloadBubblePresentation.downloadOptions(
      for: model.status, formatStatus: model.formatStatus, category: category, hasReadableEbook: hasReadableEbook)
    let icon = ItemDetailDownloadBubblePresentation.systemImage(for: kind)
    let progress = ItemDetailViewPresentation.progressFraction(for: model.status)
    let statusText = model.statusText

    switch ItemDetailDownloadBubblePresentation.tapBehavior(
      for: kind, status: model.status, formatStatus: model.formatStatus, category: category,
      hasReadableEbook: hasReadableEbook
    ) {
    case .direct:
      directDownloadBubble(kind: kind, icon: icon, statusText: statusText)

    case .menu:
      menuBubble(kind: kind, formatOptions: formatOptions, icon: icon, progress: progress)

    case .confirm:
      Button {
        isConfirmingRemove = true
      } label: {
        bubbleIcon(systemImage: icon, progressFraction: nil, kind: kind)
      }
      .disabled(!model.isActionable)
      .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
      .accessibilityLabel(statusText)
      .accessibilityHint(ItemDetailViewPresentation.primaryActionHint(for: kind))
      .confirmationDialog(
        "\(MediaActionCopy.removeDownload.title)?", isPresented: $isConfirmingRemove, titleVisibility: .visible
      ) {
        Button(ItemDetailDownloadBubblePresentation.primaryActionLabel(for: kind), role: .destructive) {
          Task { await model.remove() }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(ItemDetailViewPresentation.primaryActionHint(for: kind))
      }

    case .disabled:
      bubbleIcon(systemImage: icon, progressFraction: nil, kind: kind)
        .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
        .accessibilityLabel(statusText)

    case .explain:
      failedDownloadBubble(kind: kind, icon: icon, statusText: statusText)
    }
  }

  /// The `.menu` branch: an in-flight transfer's actions, or a mixed item's format choices. A
  /// partial pair (one format local) draws the missing format with a download badge instead of
  /// the bin, and its Cancel or Remove names the one format it acts on.
  private func menuBubble(
    kind: DownloadControlKind, formatOptions: [ItemDetailDownloadBubblePresentation.DownloadOption],
    icon: String?, progress: Double?
  ) -> some View {
    let partialPair = self.partialPair
    let removalFormat = model.removalFormat
    return Menu {
      if formatOptions.isEmpty {
        Button(
          ItemDetailDownloadBubblePresentation.primaryActionLabel(
            for: kind, removalFormat: removalFormat)
        ) {
          Task {
            await Self.performPrimaryAction(
              for: kind, category: category, model: model)
          }
        }
        if let secondaryLabel = ItemDetailDownloadBubblePresentation.secondaryActionLabel(
          for: kind, removalFormat: removalFormat)
        {
          Button(secondaryLabel, role: .destructive) {
            Task { await model.remove() }
          }
        }
      } else {
        // The row long-press menu's entries, so both surfaces draw the same glyphs. The header
        // carries the verb the short titles leave out.
        Section(MediaActionCopy.download.title) {
          ForEach(formatOptions, id: \.self) { option in
            let entry = ItemContextMenuPresentation.downloadFormatEntry(option.format)
            Button(option.label, systemImage: entry.systemImage) {
              Task { await model.requestDownload(format: option.format) }
            }
          }
        }
        if let removeLabel = ItemDetailDownloadBubblePresentation.formatMenuRemoveLabel(
          for: kind, options: formatOptions
        ) {
          Button(
            removeLabel, systemImage: MediaActionCopy.removeDownload.systemImage,
            role: .destructive
          ) {
            Task { await model.remove() }
          }
        }
      }
    } label: {
      if let partialPair {
        partialPairIcon(partialPair)
      } else {
        bubbleIcon(systemImage: icon, progressFraction: progress, kind: kind)
      }
    }
    .menuIndicator(.hidden)
    .disabled(!model.isActionable)
    .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
    .accessibilityLabel(
      partialPair?.accessibilityLabel
        ?? ItemDetailDownloadBubblePresentation.accessibilityLabel(
          statusText: model.statusText, removalFormat: removalFormat)
    )
    .accessibilityHint(
      partialPair?.accessibilityHint
        ?? ItemDetailDownloadBubblePresentation.menuAccessibilityHint(for: kind))
  }

  /// The missing medium's glyph with a small download mark at its corner: one symbol, one tap
  /// target, told apart from the other partial state by shape. Unsized, like the plain glyph, so
  /// it takes the bar's metrics (`download-bubble-sizes-only-the-ring`).
  private func partialPairIcon(_ pair: ItemDetailDownloadBubblePresentation.PartialPair) -> some View {
    Image(systemName: pair.mediaSymbol)
      .overlay(alignment: .bottomTrailing) {
        Image(systemName: pair.badgeSymbol)
          .font(.caption2.weight(.heavy))
          .imageScale(.small)
          .offset(x: 5, y: 4)
      }
      .padding(.trailing, 3)
      .contentTransition(
        ItemDetailDownloadBubblePresentation.symbolMotion(reduceMotion: reduceMotion).transition
      )
      .foregroundStyle(DownloadControlRole.tint(for: .completed))
  }

  /// A failed download says why before it acts: the alert carries the category's full reason, and
  /// retries or removes only from its buttons.
  private func failedDownloadBubble(kind: DownloadControlKind, icon: String?, statusText: String) -> some View {
    Button {
      isExplainingFailure = true
    } label: {
      bubbleIcon(systemImage: icon, progressFraction: nil, kind: kind)
    }
    .disabled(!model.isActionable)
    .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
    .accessibilityLabel(
      ItemDetailDownloadBubblePresentation.accessibilityLabel(
        statusText: statusText, removalFormat: model.removalFormat)
    )
    .accessibilityHint(ItemDetailDownloadBubblePresentation.menuAccessibilityHint(for: kind))
    .alert(
      ItemDetailDownloadBubblePresentation.failureTitle(removalFormat: model.removalFormat),
      isPresented: $isExplainingFailure
    ) {
      Button(ItemDetailDownloadBubblePresentation.tryAgainLabel) {
        Task { await model.resume() }
      }
      Button(
        ItemDetailDownloadBubblePresentation.secondaryActionLabel(
          for: kind, removalFormat: model.removalFormat)
          ?? ItemDetailDownloadBubblePresentation.removeLabel,
        role: .destructive
      ) {
        Task { await model.remove() }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(ItemDetailDownloadBubblePresentation.failureMessage(for: model.status) ?? "")
    }
  }

  /// The `.direct` branch (tap to download or resume) acts at once. Where
  /// `ItemDetailDownloadBubblePresentation.exposesSecondaryRemove`, "Remove" is a long-press menu
  /// entry and an accessibility action, so VoiceOver needn't long-press.
  @ViewBuilder
  private func directDownloadBubble(kind: DownloadControlKind, icon: String?, statusText: String) -> some View {
    let button =
      Button {
        Task {
          await Self.performPrimaryAction(
            for: kind, category: category, model: model)
        }
      } label: {
        bubbleIcon(systemImage: icon, progressFraction: nil, kind: kind)
      }
      .disabled(!model.isActionable)
      .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
      .accessibilityLabel(statusText)
      .accessibilityHint(ItemDetailViewPresentation.primaryActionHint(for: kind))

    if ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: kind),
      let secondaryLabel = ItemDetailDownloadBubblePresentation.secondaryActionLabel(
        for: kind, removalFormat: model.removalFormat)
    {
      button
        .contextMenu {
          Button(secondaryLabel, role: .destructive) {
            Task { await model.remove() }
          }
        }
        .accessibilityAction(named: Text(secondaryLabel)) {
          Task { await model.remove() }
        }
    } else {
      button
    }
  }

  /// The bubble's icon-only content: a determinate ring and download glyph while a fraction is
  /// known (downloading), otherwise a plain glyph. The custom ring keeps the active state visible
  /// in the compact Liquid Glass toolbar, where the native accessory gauge can collapse into an
  /// empty track.
  ///
  /// Only the ring is sized (`DownloadProgressRing` has no intrinsic size); the plain glyph takes
  /// the bar's metrics, as a fixed 22pt box with `.imageScale(.medium)` draws it a step smaller.
  /// `kind` colours the glyph, not the screen's `.tint`: neutral unless the state needs the
  /// listener (`DownloadControlRole`).
  @ViewBuilder
  private func bubbleIcon(
    systemImage: String?, progressFraction: Double?, kind: DownloadControlKind
  ) -> some View {
    Group {
      if let progressFraction {
        DownloadProgressRing(progressFraction: progressFraction, systemImage: systemImage)
          .frame(width: 22, height: 22)
          .imageScale(.medium)
          .fixedSize()
      } else if let systemImage {
        Image(systemName: systemImage)
          .contentTransition(
            ItemDetailDownloadBubblePresentation.symbolMotion(reduceMotion: reduceMotion)
              .transition)
      }
    }
    .foregroundStyle(DownloadControlRole.tint(for: kind))
  }

  @MainActor
  private static func performPrimaryAction(
    for kind: DownloadControlKind, category: ItemMediaCategory, model: ItemDownloadModel
  ) async {
    switch kind {
    case .notDownloaded:
      await model.requestDownload(category: category)
    case .waitingForWiFi, .queued, .completed:
      await model.remove()
    case .downloading:
      await model.pause()
    case .paused, .pausedAuth, .interrupted, .failed:
      await model.resume()
    case .deleting:
      break
    }
  }
}
