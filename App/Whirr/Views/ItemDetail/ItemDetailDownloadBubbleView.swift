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
      // Reading status in the parent toolbar would refresh the open overflow menu on every tick.
      .sensoryFeedback(trigger: ItemDetailViewPresentation.controlKind(for: model.status)) { old, new in
        ItemDetailViewPresentation.downloadHaptic(from: old, to: new)
      }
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
    let icon = ItemDetailDownloadBubblePresentation.systemImage(for: kind)
    let statusText = model.statusText

    switch ItemDetailDownloadBubblePresentation.tapBehavior(
      for: kind, status: model.status, formatStatus: model.formatStatus, category: category,
      hasReadableEbook: hasReadableEbook
    ) {
    case .direct:
      directDownloadBubble(kind: kind, icon: icon, statusText: statusText)

    case .menu:
      DownloadBubbleMenu(
        model: model,
        input: ItemDetailDownloadBubblePresentation.menuInput(
          status: model.status, formatStatus: model.formatStatus, removalFormat: model.removalFormat,
          isActionable: model.isActionable, category: category, hasReadableEbook: hasReadableEbook)
      )
      .equatable()

    case .confirm:
      Button {
        isConfirmingRemove = true
      } label: {
        bubbleIcon(systemImage: icon, kind: kind)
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
      bubbleIcon(systemImage: icon, kind: kind)
        .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
        .accessibilityLabel(statusText)

    case .explain:
      failedDownloadBubble(kind: kind, icon: icon, statusText: statusText)
    }
  }

  /// A failed download says why before it acts: the alert carries the category's full reason, and
  /// retries or removes only from its buttons.
  private func failedDownloadBubble(kind: DownloadControlKind, icon: String?, statusText: String) -> some View {
    Button {
      isExplainingFailure = true
    } label: {
      bubbleIcon(systemImage: icon, kind: kind)
    }
    .disabled(!model.isActionable)
    .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
    .accessibilityLabel(
      ItemDetailDownloadBubblePresentation.accessibilityLabel(
        statusText: statusText, removalFormat: model.removalFormat)
    )
    .accessibilityHint(
      ItemDetailDownloadBubblePresentation.canRetry(model.status)
        ? ItemDetailDownloadBubblePresentation.menuAccessibilityHint(for: kind)
        : "Shows why this download failed and how to remove it."
    )
    .alert(
      ItemDetailDownloadBubblePresentation.failureTitle(removalFormat: model.removalFormat),
      isPresented: $isExplainingFailure
    ) {
      if ItemDetailDownloadBubblePresentation.canRetry(model.status) {
        Button(ItemDetailDownloadBubblePresentation.tryAgainLabel) {
          Task { await model.resume() }
        }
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
        bubbleIcon(systemImage: icon, kind: kind)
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

  private func bubbleIcon(systemImage: String?, kind: DownloadControlKind) -> some View {
    DownloadBubbleGlyph(systemImage: systemImage, progressFraction: nil, kind: kind)
  }

  @MainActor
  static func performPrimaryAction(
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

/// The `.menu` branch: an in-flight transfer's actions, or a mixed item's format choices. A
/// partial pair (one format local) draws the missing format with a download badge instead of
/// the bin, and its Cancel or Remove names the one format it acts on.
///
/// Held still by `==` while a transfer ticks. `body` must not read the model's observed state, or
/// Observation re-runs it regardless; everything it draws arrives in `input`, and the label child
/// reads progress itself.
private struct DownloadBubbleMenu: View, Equatable {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let model: ItemDownloadModel
  let input: ItemDetailDownloadBubblePresentation.MenuInput

  static func == (lhs: DownloadBubbleMenu, rhs: DownloadBubbleMenu) -> Bool {
    lhs.model === rhs.model && lhs.input == rhs.input
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ItemDetailDownloadBubbleMenu")
    #endif
    Menu {
      if input.formatOptions.isEmpty {
        transferActions
      } else {
        formatActions
      }
    } label: {
      DownloadBubbleMenuLabel(model: model, kind: input.kind, partialPair: input.partialPair)
    }
    .menuIndicator(.hidden)
    .disabled(!input.isActionable)
    .accessibilityIdentifier(ScreenAccessibilityID.itemDetailDownloadControl)
    .accessibilityHint(
      input.partialPair?.accessibilityHint
        ?? ItemDetailDownloadBubblePresentation.menuAccessibilityHint(for: input.kind))
  }

  @ViewBuilder private var transferActions: some View {
    Button(
      ItemDetailDownloadBubblePresentation.primaryActionLabel(
        for: input.kind, removalFormat: input.removalFormat)
    ) {
      Task {
        await ItemDetailDownloadBubbleView.performPrimaryAction(
          for: input.kind, category: input.category, model: model)
      }
    }
    if let secondaryLabel = ItemDetailDownloadBubblePresentation.secondaryActionLabel(
      for: input.kind, removalFormat: input.removalFormat)
    {
      Button(secondaryLabel, role: .destructive) {
        Task { await model.remove() }
      }
    }
  }

  /// The row long-press menu's entries, so both surfaces draw the same glyphs. The header carries
  /// the verb the short titles leave out.
  @ViewBuilder private var formatActions: some View {
    Section(MediaActionCopy.download.title) {
      ForEach(input.formatOptions, id: \.self) { option in
        let entry = ItemContextMenuPresentation.downloadFormatEntry(option.format)
        Button(option.label, systemImage: entry.systemImage) {
          Task { await model.requestDownload(format: option.format) }
        }
      }
    }
    if let removeLabel = ItemDetailDownloadBubblePresentation.formatMenuRemoveLabel(
      for: input.kind, options: input.formatOptions
    ) {
      Button(
        removeLabel, systemImage: MediaActionCopy.removeDownload.systemImage,
        role: .destructive
      ) {
        Task { await model.remove() }
      }
    }
  }
}

/// The menu's label. It reads the status itself, so a transfer tick redraws the ring and the
/// spoken percentage without rebuilding the menu around them.
private struct DownloadBubbleMenuLabel: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let model: ItemDownloadModel
  let kind: DownloadControlKind
  let partialPair: ItemDetailDownloadBubblePresentation.PartialPair?

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ItemDetailDownloadBubbleMenuLabel")
    #endif
    Group {
      if let partialPair {
        partialPairIcon(partialPair)
      } else {
        DownloadBubbleGlyph(
          systemImage: ItemDetailDownloadBubblePresentation.systemImage(for: kind),
          progressFraction: ItemDetailViewPresentation.progressFraction(for: model.status),
          kind: kind)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      partialPair?.accessibilityLabel
        ?? ItemDetailDownloadBubblePresentation.accessibilityLabel(
          statusText: model.statusText, removalFormat: model.removalFormat))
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
private struct DownloadBubbleGlyph: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let systemImage: String?
  let progressFraction: Double?
  let kind: DownloadControlKind

  var body: some View {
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
}
