import AppModel
import DesignSystem
import Persistence
import Testing

@testable import Whirr

/// `ItemDetailDownloadBubblePresentation` derives the toolbar download bubble's tap behaviour from
/// `DownloadControlKind` alone, as a pure derivation tested without rendering.
struct ItemDetailDownloadBubblePresentationTests {
  // Toolbar order is load-bearing: the bookmark and bubble hide until resolved and a trailing
  // group grows leftward, so both must precede the ellipsis. (What the action row may draw is
  // fenced by `Scripts/source-rules/item.toml`.)
  @Test("the trailing toolbar orders the bookmark, the download bubble, then the overflow")
  func secondaryActionsShareTheToolbarGroup() throws {
    let source = try ViewSourceScan.source(declaring: "ItemDetailView")
    let itemDetailText = try ViewSourceScan.executableText(of: source)

    let bookmark = try #require(itemDetailText.range(of: "savedToolbarButton(actions: actions)"))
    let bubble = try #require(itemDetailText.range(of: "ItemDetailDownloadBubbleView("))
    let overflow = try #require(itemDetailText.range(of: "overflowMenu(item: item"))
    #expect(bookmark.lowerBound < bubble.lowerBound)
    #expect(bubble.lowerBound < overflow.lowerBound)
  }

  @Test("an ebook keeps its Chapters opener while its reader affordance is unresolved")
  func ebookKeepsChaptersWhenReaderActionIsUnavailable() {
    #expect(
      ItemDetailActionLayout.resolve(
        capability: .ebook,
        hasVisibleReadAction: false,
        isAccessibilitySize: false)
        == .horizontal([.chapters]))
  }

  /// Every glyph the bubble draws is unenclosed. An enclosed symbol spends its bounding box on the
  /// ring and draws the mark small, so `arrow.down.circle` sat a size below the bare bookmark,
  /// trash and ellipsis beside it, and became a bare `arrow.down` once a transfer started.
  @Test("no toolbar bubble glyph is enclosed")
  func bubbleGlyphsAreUnenclosed() {
    for kind in DownloadControlKind.allCases {
      guard let systemImage = ItemDetailDownloadBubblePresentation.systemImage(for: kind) else {
        continue
      }
      #expect(
        ItemDetailDownloadBubblePresentation.isEnclosed(systemImage) == false,
        "\(kind) draws \(systemImage), which is enclosed")
    }

    #expect(ItemDetailDownloadBubblePresentation.systemImage(for: .notDownloaded) == "arrow.down")
    #expect(
      ItemDetailDownloadBubblePresentation.systemImage(for: .notDownloaded)
        == ItemDetailDownloadBubblePresentation.systemImage(for: .downloading),
      "starting a download must not change the glyph's size")

    // The table still recognises an enclosed form, so the check above cannot pass by failing to
    // detect one.
    #expect(ItemDetailDownloadBubblePresentation.isEnclosed("arrow.down.circle"))
    #expect(ItemDetailDownloadBubblePresentation.isEnclosed("lock.circle"))
  }

  /// Only the ring branch is sized: `DownloadProgressRing` strokes a circle, which has no intrinsic
  /// size. The plain glyph must not inherit that box or its `.imageScale(.medium)`, or it draws a
  /// step smaller than its neighbours in the toolbar group.
  @Test("only the progress ring is given a fixed size")
  func onlyTheProgressRingIsSized() throws {
    let source = try ViewSourceScan.source(declaring: "ItemDetailDownloadBubbleView")
    let text = try ViewSourceScan.executableText(of: source)

    let ring = try #require(text.range(of: "DownloadProgressRing("))
    let sized = try #require(text.range(of: ".frame(width: 22, height: 22)"))
    #expect(ring.lowerBound < sized.lowerBound)
  }

  @Test("the finished badge drops scale and spring motion under Reduce Motion")
  func finishedBadgeMotionRespectsReduceMotion() {
    #expect(ItemDetailViewPresentation.finishedBadgeMotion(reduceMotion: false) == .scaleAndFade)
    #expect(ItemDetailViewPresentation.finishedBadgeMotion(reduceMotion: true) == .fadeOnly)
  }

  @Test("download symbols replace immediately under Reduce Motion")
  func downloadSymbolMotionRespectsReduceMotion() {
    #expect(ItemDetailDownloadBubblePresentation.symbolMotion(reduceMotion: false) == .replace)
    #expect(ItemDetailDownloadBubblePresentation.symbolMotion(reduceMotion: true) == .immediate)
  }

  @Test("not-yet-downloaded taps directly to start a download, with nothing to remove yet")
  func notDownloadedIsDirectWithNoRemove() {
    #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: .notDownloaded) == .direct)
    #expect(ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: .notDownloaded) == false)
  }

  @Test("paused-family states tap directly to resume, and expose a reachable remove action")
  func pausedFamilyIsDirectWithRemove() {
    let pausedFamily: [DownloadControlKind] = [.paused, .pausedAuth, .interrupted]
    for kind in pausedFamily {
      #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: kind) == .direct)
      #expect(ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: kind) == true)
    }
  }

  /// A failed download's glyph alone says nothing about why, and retrying blind repeats a failure
  /// that only the server can clear, so the tap explains before it acts, as a podcast row does.
  @Test("a failed download explains itself on tap, offering Try Again and Remove")
  func failedExplainsOnTap() {
    #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: .failed) == .explain)
    #expect(ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: .failed) == false)
    #expect(ItemDetailDownloadBubblePresentation.failureTitle == "Download failed")
    #expect(ItemDetailDownloadBubblePresentation.tryAgainLabel == "Try Again")
    #expect(ItemDetailDownloadBubblePresentation.removeLabel == "Remove")
    #expect(
      ItemDetailDownloadBubblePresentation.menuAccessibilityHint(for: .failed)
        == "Shows why this download failed and offers to try again or remove it.")
  }

  @Test("the failure explanation is the category's full reason, and absent when nothing failed")
  func failureMessageIsTheCategoryReason() {
    #expect(!ItemDetailDownloadBubblePresentation.canRetry(.failed(category: .sizeMismatch)))
    #expect(ItemDetailDownloadBubblePresentation.canRetry(.failed(category: .transport)))
    #expect(
      ItemDetailDownloadBubblePresentation.failureMessage(for: .failed(category: .sizeMismatch))
        == ItemDownloadCopy.failureReason(category: .sizeMismatch))
    #expect(ItemDetailDownloadBubblePresentation.failureMessage(for: .paused) == nil)
    #expect(ItemDetailDownloadBubblePresentation.failureMessage(for: .completed) == nil)
  }

  @Test("a failure with a scheduled retry explains it as a reason only, and keeps the title")
  func failureMessageForAScheduledRetryIsReasonOnly() {
    let status = ItemDownloadStatus.failed(category: .transport, retryScheduled: true)
    let message = ItemDetailDownloadBubblePresentation.failureMessage(for: status)
    #expect(message == "It will retry automatically.")
    #expect(message?.hasPrefix(ItemDetailDownloadBubblePresentation.failureTitle) == false)
    #expect(
      ItemDetailDownloadBubblePresentation.failureMessage(
        for: .failed(category: .transport, retryScheduled: false))
        == ItemDownloadCopy.failureReason(category: .transport))
    #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: .failed) == .explain)
  }

  @Test("in-flight download states open a menu of actions")
  func inFlightStatesOpenMenu() {
    let inFlight: [DownloadControlKind] = [.waitingForWiFi, .queued, .downloading]
    for kind in inFlight {
      #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: kind) == .menu)
      #expect(ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: kind) == false)
    }
  }

  @Test("a completed download becomes a trash control that offers deletion")
  func completedOffersDeletion() {
    #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: .completed) == .confirm)
    #expect(ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: .completed) == false)
    #expect(ItemDetailDownloadBubblePresentation.systemImage(for: .completed) == "trash")
    #expect(ItemDetailDownloadBubblePresentation.primaryActionLabel(for: .completed) == "Remove Download")
  }

  @Test("an active download shows its download glyph inside the progress ring")
  func activeDownloadUsesTheDownloadGlyphWithProgress() {
    #expect(ItemDetailDownloadBubblePresentation.primaryActionLabel(for: .downloading) == "Pause")
    #expect(ItemDetailDownloadBubblePresentation.systemImage(for: .downloading) == "arrow.down")
    #expect(
      ItemDetailDownloadBubblePresentation.menuAccessibilityHint(for: .downloading)
        == "Shows options to pause or remove this download.")

    for kind in DownloadControlKind.allCases where kind != .downloading {
      #expect(ItemDetailDownloadBubblePresentation.primaryActionLabel(for: kind) != "Pause")
    }
  }

  @Test("a mid-removal download disables the bubble entirely")
  func deletingDisables() {
    #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: .deleting) == .disabled)
    #expect(ItemDetailDownloadBubblePresentation.exposesSecondaryRemove(for: .deleting) == false)
  }

  @Test("every kind maps to exactly one tap behavior")
  func everyKindHasABehavior() {
    let behaviors = DownloadControlKind.allCases.map(ItemDetailDownloadBubblePresentation.tapBehavior(for:))
    #expect(behaviors.count == DownloadControlKind.allCases.count)
  }

  @Test("a mixed item that is not downloaded offers audiobook, ebook, then both")
  func mixedNotDownloadedOffersAllFormatsInOrder() {
    let options = ItemDetailDownloadBubblePresentation.downloadOptions(
      for: .notDownloaded,
      formatStatus: ItemFormatDownloadStatus(),
      category: .audiobook,
      hasReadableEbook: true)

    #expect(options.map(\.label) == ["Audiobook", "eBook", "Both"])
    #expect(
      ItemDetailDownloadBubblePresentation.tapBehavior(
        for: .notDownloaded, status: .notDownloaded, formatStatus: ItemFormatDownloadStatus(),
        category: .audiobook, hasReadableEbook: true) == .menu)
  }

  @Test("a mixed item with only audio local offers the missing ebook and removal")
  func mixedAudioOnlyOffersEbookAndRemove() {
    let options = ItemDetailDownloadBubblePresentation.downloadOptions(
      for: .completed,
      formatStatus: ItemFormatDownloadStatus(audio: .completed),
      category: .audiobook,
      hasReadableEbook: true)

    #expect(options.map(\.label) == ["eBook"])
    #expect(
      ItemDetailDownloadBubblePresentation.tapBehavior(
        for: .completed, status: .completed,
        formatStatus: ItemFormatDownloadStatus(audio: .completed), category: .audiobook,
        hasReadableEbook: true) == .menu)
    #expect(
      ItemDetailDownloadBubblePresentation.formatMenuRemoveLabel(
        for: .completed, options: options) == "Remove Audiobook")
  }

  @Test("a mixed item with only ebook local offers the missing audiobook and removal")
  func mixedEbookOnlyOffersAudiobookAndRemove() {
    let options = ItemDetailDownloadBubblePresentation.downloadOptions(
      for: .completed,
      formatStatus: ItemFormatDownloadStatus(ebook: .completed),
      category: .audiobook,
      hasReadableEbook: true)

    #expect(options.map(\.label) == ["Audiobook"])
    #expect(
      ItemDetailDownloadBubblePresentation.tapBehavior(
        for: .completed, status: .completed,
        formatStatus: ItemFormatDownloadStatus(ebook: .completed), category: .audiobook,
        hasReadableEbook: true) == .menu)
    #expect(
      ItemDetailDownloadBubblePresentation.formatMenuRemoveLabel(
        for: .completed, options: options) == "Remove eBook")
  }

  @Test("a mixed item with both formats local offers removal without format downloads")
  func mixedBothCompletedOffersOnlyRemoval() {
    let status = ItemFormatDownloadStatus(audio: .completed, ebook: .completed)

    #expect(
      ItemDetailDownloadBubblePresentation.downloadOptions(
        for: .completed, formatStatus: status, category: .audiobook, hasReadableEbook: true
      ).isEmpty)
    #expect(
      ItemDetailDownloadBubblePresentation.formatMenuRemoveLabel(
        for: .completed, options: []) == nil)
    #expect(
      ItemDetailDownloadBubblePresentation.tapBehavior(
        for: .completed, status: .completed, formatStatus: status, category: .audiobook,
        hasReadableEbook: true) == .confirm)
    #expect(ItemDetailDownloadBubblePresentation.primaryActionLabel(for: .completed) == "Remove Download")
  }

  @Test("single-format and podcast items keep the one-tap download")
  func singleFormatItemsKeepDirectDownload() {
    for (category, hasReadableEbook) in [
      (ItemMediaCategory.audiobook, false),
      (.ebook, true),
      (.podcast, false),
    ] {
      #expect(
        ItemDetailDownloadBubblePresentation.downloadOptions(
          for: .notDownloaded, formatStatus: ItemFormatDownloadStatus(), category: category,
          hasReadableEbook: hasReadableEbook
        ).isEmpty)
      #expect(ItemDetailDownloadBubblePresentation.tapBehavior(for: .notDownloaded) == .direct)
    }
  }

  @Test("a PDF-sidecar audiobook never exposes ebook or both options")
  func pdfSidecarAudiobookKeepsDirectAudioDownload() {
    let options = ItemDetailDownloadBubblePresentation.downloadOptions(
      for: .notDownloaded,
      formatStatus: ItemFormatDownloadStatus(),
      category: .audiobook,
      hasReadableEbook: false)

    #expect(options.isEmpty)
    #expect(
      ItemDetailDownloadBubblePresentation.tapBehavior(
        for: .notDownloaded, status: .notDownloaded,
        formatStatus: ItemFormatDownloadStatus(), category: .audiobook,
        hasReadableEbook: false) == .direct)
  }

  @Test("mixed in-flight states retain their item-level menu behavior")
  func mixedInFlightStatesStayItemLevel() {
    let formatStatus = ItemFormatDownloadStatus(audio: .downloading(progressFraction: 0.4))

    #expect(
      ItemDetailDownloadBubblePresentation.downloadOptions(
        for: .downloading(progressFraction: 0.4), formatStatus: formatStatus,
        category: .audiobook, hasReadableEbook: true
      ).isEmpty)
    #expect(
      ItemDetailDownloadBubblePresentation.tapBehavior(
        for: .downloading, status: .downloading(progressFraction: 0.4),
        formatStatus: formatStatus, category: .audiobook, hasReadableEbook: true) == .menu)
  }

  // MARK: - A partial pair names the missing format

  @Test("a partial pair draws the missing format's glyph with a download badge, never the bin")
  func partialPairDrawsTheMissingFormat() throws {
    let ebookLocal = try #require(
      ItemDetailDownloadBubblePresentation.partialPair(for: .completed, options: [.audio]))
    #expect(ebookLocal.missing == .audio)
    #expect(ebookLocal.mediaSymbol == "headphones")
    #expect(ebookLocal.badgeSymbol == "arrow.down")
    #expect(ebookLocal.accessibilityLabel == "eBook downloaded. Download Audiobook")
    #expect(ebookLocal.accessibilityHint == "Also offers to remove the eBook.")

    let audioLocal = try #require(
      ItemDetailDownloadBubblePresentation.partialPair(for: .completed, options: [.ebook]))
    #expect(audioLocal.missing == .ebook)
    #expect(audioLocal.mediaSymbol == "book")
    #expect(audioLocal.accessibilityLabel == "Audiobook downloaded. Download eBook")
    #expect(audioLocal.accessibilityHint == "Also offers to remove the audiobook.")

    // The two partial states differ by shape, not by fill or colour.
    #expect(ebookLocal.mediaSymbol != audioLocal.mediaSymbol)
    for glyph in [ebookLocal.mediaSymbol, ebookLocal.badgeSymbol, audioLocal.mediaSymbol] {
      #expect(ItemDetailDownloadBubblePresentation.isEnclosed(glyph) == false)
    }
  }

  @Test("neither, both and in-flight states are not a partial pair")
  func onlyTheRestingPartialStatesArePartialPairs() {
    #expect(
      ItemDetailDownloadBubblePresentation.partialPair(
        for: .notDownloaded, options: [.audio, .ebook, .both]) == nil)
    #expect(ItemDetailDownloadBubblePresentation.partialPair(for: .completed, options: []) == nil)
    #expect(
      ItemDetailDownloadBubblePresentation.partialPair(for: .downloading, options: []) == nil)
  }

  @Test("a mixed item's bubble waits for its format status; a single-format item does not")
  func theBubbleWaitsForFormatStatusOnlyWhenItPicksAGlyphFromIt() {
    typealias P = ItemDetailDownloadBubblePresentation
    #expect(
      P.isReadyToShow(
        hasResolvedStatus: true, hasResolvedFormatStatus: false, category: .audiobook,
        hasReadableEbook: true) == false)
    #expect(
      P.isReadyToShow(
        hasResolvedStatus: true, hasResolvedFormatStatus: true, category: .audiobook,
        hasReadableEbook: true))
    #expect(
      P.isReadyToShow(
        hasResolvedStatus: true, hasResolvedFormatStatus: false, category: .audiobook,
        hasReadableEbook: false))
    #expect(
      P.isReadyToShow(
        hasResolvedStatus: false, hasResolvedFormatStatus: true, category: .audiobook,
        hasReadableEbook: true) == false)
  }

  @Test("a transfer beside a completed format names that format in its actions and status")
  func scopedTransferNamesItsFormat() {
    typealias P = ItemDetailDownloadBubblePresentation
    #expect(P.primaryActionLabel(for: .queued, removalFormat: .audio) == "Cancel Audiobook")
    #expect(P.primaryActionLabel(for: .waitingForWiFi, removalFormat: .ebook) == "Cancel eBook")
    #expect(P.primaryActionLabel(for: .downloading, removalFormat: .audio) == "Pause")
    #expect(P.secondaryActionLabel(for: .downloading, removalFormat: .audio) == "Remove Audiobook")
    #expect(P.secondaryActionLabel(for: .failed, removalFormat: .ebook) == "Remove eBook")
    #expect(P.failureTitle(removalFormat: .audio) == "Audiobook download failed")
    #expect(
      P.accessibilityLabel(statusText: "Waiting for Wi-Fi", removalFormat: .audio)
        == "Audiobook. Waiting for Wi-Fi")

    // Without a completed sibling the item-level copy is unchanged.
    #expect(P.primaryActionLabel(for: .queued, removalFormat: nil) == "Cancel")
    #expect(P.secondaryActionLabel(for: .downloading, removalFormat: nil) == "Remove")
    #expect(P.failureTitle(removalFormat: nil) == ItemDownloadCopy.failedTitle)
    #expect(P.accessibilityLabel(statusText: "Queued", removalFormat: nil) == "Queued")
  }

  @Test("only both formats complete retire the switching tip")
  func onlyACompletedPairRetiresTheTip() {
    #expect(
      SwitchFormatsTipPolicy.completesPair(
        ItemFormatDownloadStatus(audio: .completed, ebook: .completed)))
    #expect(
      SwitchFormatsTipPolicy.completesPair(
        ItemFormatDownloadStatus(audio: .queued, ebook: .completed)) == false)
    #expect(
      SwitchFormatsTipPolicy.completesPair(
        ItemFormatDownloadStatus(audio: .completed, ebook: .notDownloaded)) == false)
  }

  @Test("the reader over item detail holds the switching tip back")
  func theReaderHoldsTheTipBack() {
    #expect(SwitchFormatsTipPolicy.offersTip(isPartialPair: true, isReaderPresented: false))
    #expect(SwitchFormatsTipPolicy.offersTip(isPartialPair: true, isReaderPresented: true) == false)
    #expect(SwitchFormatsTipPolicy.offersTip(isPartialPair: false, isReaderPresented: false) == false)
  }

  @MainActor
  @Test("a transfer's progress leaves the menu's inputs equal")
  func progressLeavesMenuInputsEqual() {
    #expect(
      menuInput(.downloading(progressFraction: 0.1), audio: .downloading(progressFraction: 0.1))
        == menuInput(.downloading(progressFraction: 0.9), audio: .downloading(progressFraction: 0.9)))
    // With a readable ebook, where the menu can carry format entries.
    #expect(
      menuInput(
        .downloading(progressFraction: 0.1), audio: .downloading(progressFraction: 0.1),
        ebook: .completed, hasReadableEbook: true)
        == menuInput(
          .downloading(progressFraction: 0.9), audio: .downloading(progressFraction: 0.9),
          ebook: .completed, hasReadableEbook: true))
  }

  @MainActor
  @Test("every change the menu draws changes its inputs")
  func realChangesAlterMenuInputs() {
    let downloading = menuInput(.downloading(progressFraction: 0.5))
    // Kind.
    #expect(downloading != menuInput(.queued))
    // Removal format.
    #expect(downloading != menuInput(.downloading(progressFraction: 0.5), removalFormat: .audio))
    // Actionability.
    #expect(downloading != menuInput(.downloading(progressFraction: 0.5), isActionable: false))
    // Format options.
    #expect(
      menuInput(.notDownloaded, hasReadableEbook: true)
        != menuInput(.notDownloaded, hasReadableEbook: false))
    // The partial pair's missing format, with the kind unchanged.
    #expect(
      menuInput(.completed, audio: .completed, hasReadableEbook: true)
        != menuInput(.completed, ebook: .completed, hasReadableEbook: true))
  }

  @MainActor
  private func menuInput(
    _ status: ItemDownloadStatus, audio: ItemDownloadStatus = .notDownloaded,
    ebook: ItemDownloadStatus = .notDownloaded, removalFormat: ItemDownloadFormat? = nil,
    isActionable: Bool = true, hasReadableEbook: Bool = false
  ) -> ItemDetailDownloadBubblePresentation.MenuInput {
    ItemDetailDownloadBubblePresentation.menuInput(
      status: status, formatStatus: ItemFormatDownloadStatus(audio: audio, ebook: ebook),
      removalFormat: removalFormat, isActionable: isActionable, category: .audiobook,
      hasReadableEbook: hasReadableEbook)
  }
}
