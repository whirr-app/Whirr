import AppModel
import DesignSystem
import Persistence
import PlayerCore
import SwiftUI

/// The scrubber and its elapsed/remaining clocks. Owns the in-flight `scrubPreview` (used nowhere
/// else on the page) and reads the per-tick playhead, so only this block redraws each tick.
struct PlaybackTimelineSection: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let player: any PlaybackControlling
  let playback: PlaybackModel
  let itemID: String
  let episodeID: String?
  let fallbackChapterMap: PlaybackChapterMap?
  let fallbackTotalDuration: Double?
  let isEnabled: Bool
  let timelineReadoutStyle: CoverAmbientPalette.TimelineReadoutStyle
  let seekFeedback: SeekFeedbackState

  @AppStorage(SkipIntervalConfiguration.forwardStorageKey)
  private var storedForwardSkipSeconds = SkipIntervalConfiguration.defaultForwardSeconds
  @AppStorage(SkipIntervalConfiguration.backwardStorageKey)
  private var storedBackwardSkipSeconds = SkipIntervalConfiguration.defaultBackwardSeconds

  /// Where the in-flight scrub currently points, `nil` when nothing is being dragged. Every
  /// time-derived readout here follows this while it is set: without it the listener drags a bar
  /// across ten hours with the clock still frozen on where they started.
  @State private var scrubPreview: ScrubPreview?
  @State private var preview: (identity: ListeningIdentity, model: AdSkipCardStatusModel)?
  @State private var scrubberWidth: CGFloat = 0
  @State private var bubbleSize: CGSize = .zero
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.ambientProgressFill) private var progressFill

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("PlaybackTimelineSection")
    #endif
    let state = player.state
    let liveItem = ExpandedPlayerPresentation.livePlayerItem(
      itemID: itemID, episodeID: episodeID, loadedItemID: playback.loadedItemID,
      loadedEpisodeID: playback.loadedEpisodeID, playerItem: state.item)
    let total = liveItem?.timeline.totalDuration ?? fallbackTotalDuration
    let chapterMap = liveItem?.chapters ?? fallbackChapterMap
    let scope = scope(chapterMap: chapterMap, totalDuration: total)
    let displayedTime = displayedGlobalTime(chapterMap: chapterMap, totalDuration: total)
    let isScrubbing = scrubPreview != nil
    let displayedFraction = PlayerTimeFormatting.scopedFraction(
      currentTime: effectivePosition, start: scope.start, end: scope.end)
    let feedbackContent = SeekFeedbackPresentation.resolved(
      scrub: scrubPreview.map { _ in displayedTime - scope.start },
      skip: seekFeedback.skipDeltaSeconds)
    let feedbackFraction = scrubPreview?.fraction ?? displayedFraction
    // `state.rate` is only this title's rate while this title is the one loaded. This section
    // also renders a retained item, and PlayerCore resets to 1x when it goes idle, so a 1.8x
    // book's own player screen would otherwise quote its remaining time at 1x.
    let effectiveRate = liveItem == nil ? playback.effectiveRate(for: itemID) : state.rate
    let chapterClocks = PlayerTimeFormatting.scopedChapterClocks(
      currentTime: displayedTime, start: scope.start, end: scope.end)
    let previewID = playback.adBreakPreviewIdentity
    let adBreaks = timelineBreaks(previewID: previewID)
    let breakSituation = AdBreakTimelinePresentation.situation(
      breaks: adBreaks, time: displayedTime, isScrubbing: isScrubbing, scopeStart: scope.start,
      scopeEnd: scope.end)

    return VStack(spacing: WhirrSpacing.xxSmall) {
      PlaybackScrubber(
        // The bar spans the current chapter, not the book: the fill and the drag both measure the
        // chapter the playhead is in. See `PlayerTimeFormatting`'s chapter-scoping note for why.
        progressFraction: displayedFraction,
        accessibilityLabel: "Playback position",
        accessibilityValue: PlayerTimeFormatting.scopedAccessibilityValue(
          currentTime: displayedTime, start: scope.start, end: scope.end, totalDuration: total,
          playbackRate: effectiveRate,
          adBreakClause: breakSituation.flatMap(AdBreakTimelinePresentation.accessibilityClause)),
        onAdjust: { direction in
          // Routed through targeted `skip`, not a raw player seek: it prepares a session on
          // demand for a retained-but-inactive item, as the transport row does.
          let forward = direction == .increment
          let storedSeconds = forward ? storedForwardSkipSeconds : storedBackwardSkipSeconds
          let interval = Double(
            SkipIntervalConfiguration.resolvedSeconds(storedSeconds, forward: forward))
          let delta = forward ? interval : -interval
          Task { await playback.adjust(itemID: itemID, episodeID: episodeID, by: delta) }
        },
        onSeek: { fraction in
          // The scrubber reports a chapter-relative fraction; project it back to a global offset
          // before seeking, or the seek lands at that fraction of the whole book instead.
          // `startOrSeek` prepares a session on demand when this item isn't active yet.
          let offset = PlayerTimeFormatting.scopedTime(fraction: fraction, start: scope.start, end: scope.end)
          Task {
            await playback.startOrSeek(
              itemID: itemID, toGlobalOffset: offset, episodeID: episodeID)
          }
        },
        onScrub: { preview in
          if preview != nil, scrubPreview == nil {
            seekFeedback.cancelSkipEpisode()
          }
          scrubPreview = preview
        },
        fillColor: progressFill,
        marks: AdBreakTimelinePresentation.marks(
          breaks: adBreaks, scopeStart: scope.start, scopeEnd: scope.end)
      )
      .disabled(isEnabled == false)
      .accessibilityIdentifier(PlayerAccessibilityID.expandedScrubber)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        scrubberWidth = $0
      }
      .overlay(alignment: .topLeading) {
        if let feedbackContent {
          let text: String =
            switch feedbackContent {
            case .scrub(let targetSeconds):
              SeekFeedbackPresentation.scrubLabel(targetSeconds: targetSeconds)
            case .skip(let deltaSeconds):
              SeekFeedbackPresentation.skipLabel(deltaSeconds: deltaSeconds)
            }

          SeekFeedbackBubble(text: text)
            .onGeometryChange(for: CGSize.self) {
              $0.size
            } action: {
              bubbleSize = $0
            }
            .offset(
              x: SeekFeedbackPresentation.bubbleCenter(
                trackWidth: scrubberWidth, bubbleWidth: bubbleSize.width, fraction: feedbackFraction),
              y: (PlayerMetric.scrubberHitTargetHeight
                - (isScrubbing ? PlayerMetric.scrubberActiveTrackHeight : PlayerMetric.scrubberVisualTrackHeight))
                / 2 - bubbleSize.height - PlayerMetric.seekFeedbackTrackGap
            )
            .transition(
              .opacity.combined(with: reduceMotion ? .identity : .scale(scale: 0.9)))
        }
      }
      .animation(
        PlayerMotion.seekFeedbackAnimation(reduceMotion: reduceMotion),
        value: feedbackContent != nil)

      PlaybackTimelineReadout(
        playback: playback,
        elapsed: chapterClocks.elapsed,
        remaining: chapterClocks.remaining,
        centre: centre(
          breakSituation: breakSituation, isChapter: scope.isChapter, displayedTime: displayedTime,
          totalDuration: total, playbackRate: effectiveRate),
        isScrubbing: isScrubbing,
        style: timelineReadoutStyle)
    }
    .task(id: previewID) {
      preview = nil
      guard let previewID, let episodeID = previewID.episodeID else { return }
      let model = AdSkipCardStatusModel(
        itemID: previewID.itemID, episodeID: episodeID, source: .live)
      preview = (previewID, model)
      await model.follow()
    }
  }

  private func timelineBreaks(previewID: ListeningIdentity?) -> AdSkipBreaks? {
    // A task can outlive the render that requested it. Never lend its marks to another episode.
    if let previewID, previewID.itemID == itemID, previewID.episodeID == episodeID,
      preview?.identity == previewID
    {
      return preview?.model.breaks
    }
    guard playback.loadedItemID == itemID, playback.loadedEpisodeID == episodeID else { return nil }
    return playback.adBreaks
  }

  private func centre(
    breakSituation: AdBreakTimelinePresentation.Situation?, isChapter: Bool, displayedTime: Double,
    totalDuration: Double?, playbackRate: Double
  ) -> AdBreakTimelinePresentation.Centre? {
    AdBreakTimelinePresentation.centre(
      precisionLabel: scrubPreview.flatMap { ExpandedPlayerView.precisionLabel($0.speed) },
      situation: breakSituation, isChapter: isChapter,
      remainingLabel: PlayerTimeFormatting.bookRemainingLabel(
        currentTime: displayedTime, totalDuration: totalDuration, playbackRate: playbackRate,
        isEpisode: episodeID != nil))
  }

  /// The chapter window the scrubber spans: the chapter that owns the live or metadata-backed
  /// playhead, falling back to the whole book for a chapterless book or a position in a gap.
  /// Resolved at the live playhead (not the scrub preview) so an in-flight drag, which stays
  /// inside this window, can never re-scope the bar out from under itself.
  private func scope(chapterMap: PlaybackChapterMap?, totalDuration: Double?) -> PlaybackScope {
    let total = totalDuration ?? 0
    guard let chapter = chapterMap?.currentChapter(at: effectivePosition) else {
      return PlaybackScope(start: 0, end: total, isChapter: false)
    }
    return PlaybackScope(start: chapter.start, end: chapter.end, isChapter: true)
  }

  /// The global time every readout on the page should show: where the finger points while a scrub
  /// is in flight (the chapter-relative preview fraction projected back onto the chapter window),
  /// otherwise the displayed playhead (`effectivePosition`).
  private func displayedGlobalTime(
    chapterMap: PlaybackChapterMap?, totalDuration: Double?
  ) -> Double {
    guard let fraction = scrubPreview?.fraction else { return effectivePosition }
    let scope = scope(chapterMap: chapterMap, totalDuration: totalDuration)
    return PlayerTimeFormatting.scopedTime(fraction: fraction, start: scope.start, end: scope.end)
  }

  /// The live playhead once a session for this item exists, otherwise the retained projection's
  /// saved position (`PlaybackModel.displayedPositionSeconds`), never the stale
  /// `playback.currentTime` left over from whichever item was last active. A finished retained
  /// item reads as played to its end.
  private var effectivePosition: Double {
    ExpandedPlayerPresentation.timelinePositionSeconds(
      itemID: itemID, episodeID: episodeID,
      savedPosition: playback.displayedPositionSeconds(
        itemID: itemID, episodeID: episodeID, persisted: 0),
      displayedItem: playback.displayedItem,
      isLoaded: playback.loadedItemID == itemID && playback.loadedEpisodeID == episodeID,
      totalDuration: fallbackTotalDuration)
  }
}

/// The sub-window of the book timeline the scrubber spans. `isChapter` distinguishes a genuine
/// chapter narrowing (draw the book-remaining label; the bar means the chapter) from the whole-book
/// fallback used for a chapterless book or a gap between chapters (where a book-remaining label
/// would only repeat the right-hand remainder).
private struct PlaybackScope {
  let start: Double
  let end: Double
  let isChapter: Bool
}

/// The elapsed and remaining clocks, with the slot centred between them, which an ad skip receipt
/// takes over while it shows. The clocks and centre line come from `PlaybackTimelineSection`, which
/// stays the one per-tick reader of the playhead; `playback` is read only for the receipt.
private struct PlaybackTimelineReadout: View {
  typealias Centre = AdBreakTimelinePresentation.Centre

  let playback: PlaybackModel
  let elapsed: String
  let remaining: String
  let centre: Centre?
  let isScrubbing: Bool
  let style: CoverAmbientPalette.TimelineReadoutStyle

  @State private var receipt: PlaybackSkipReceipt?
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var rowWidth: CGFloat = 0
  @State private var elapsedWidth: CGFloat = 0
  @State private var remainingWidth: CGFloat = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// The slot may use the row's middle out to whichever clock is wider, less a clear margin each
  /// side, so a centred line never touches either clock.
  private var slotWidth: CGFloat {
    max(0, rowWidth - 2 * (max(elapsedWidth, remainingWidth) + WhirrSpacing.xSmall))
  }

  private var drawsReceipt: Bool {
    PlaybackTimelineReadoutLayout.drawsReceipt(
      hasReceipt: receipt != nil, isScrubbing: isScrubbing, slotWidth: slotWidth)
  }

  private var clockLimit: CGFloat? {
    PlaybackTimelineReadoutLayout.clockLimit(
      rowWidth: rowWidth, reservesReceipt: receipt != nil && !isScrubbing)
  }

  var body: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout = stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(ZStackLayout())
    layout {
      HStack {
        Text(elapsed)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.width
          } action: {
            elapsedWidth = $0
          }
          .frame(maxWidth: clockLimit, alignment: .leading)
        Spacer(minLength: 0)
        Text(remaining)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.width
          } action: {
            remainingWidth = $0
          }
          .frame(maxWidth: clockLimit, alignment: .trailing)
      }
      // Shrinks the clocks only while they are capped for a receipt.
      .lineLimit(clockLimit == nil ? nil : 1)
      .minimumScaleFactor(clockLimit == nil ? 1 : 0.6)

      centreLine
        .opacity(
          PlaybackTimelineReadoutLayout.hidesCentreLine(
            hasReceipt: receipt != nil, isScrubbing: isScrubbing, slotWidth: slotWidth) ? 0 : 1
        )
        .lineLimit(stacked ? nil : 1)
        .frame(width: stacked ? nil : slotWidth)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(style.ink.opacity(style.centeredOpacity))
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      rowWidth = $0
    }
    .font(.caption.monospacedDigit().weight(.medium))
    .foregroundStyle(
      style.ink.opacity(isScrubbing ? style.scrubbingOpacity : style.regularOpacity)
    )
    .animation(
      PlayerMotion.timelineScrubbingAnimation(reduceMotion: reduceMotion), value: isScrubbing
    )
    .accessibilityHidden(true)
    .frame(minHeight: 30)
    // Only the clocks are redundant to VoiceOver. The pill extends its hit area down
    // into the transport spacing, never up into the scrubber's drag target.
    .overlay(alignment: .top) {
      if let receipt, drawsReceipt {
        AdSkipReceiptCapsule(
          receipt: receipt,
          onUndo: {
            self.receipt = nil
            playback.undoLastSkip()
          },
          onDismiss: { self.receipt = nil }
        )
        .frame(maxWidth: slotWidth)
        .transition(.opacity)
      }
    }
    .animation(PlayerMotion.timelineReadoutAnimation(reduceMotion: reduceMotion), value: receipt)
    .tracksAdSkipReceipt(playback, visible: $receipt, extendsForVoiceOver: true)
  }

  @ViewBuilder private var centreLine: some View {
    let transition = AnyTransition.opacity.animation(
      PlayerMotion.timelineReadoutAnimation(reduceMotion: reduceMotion))
    switch centre {
    case .precision(let label):
      Text(label).transition(transition)
    case .adBreak(let line):
      // The short form when the full one would reach a clock; nothing when neither fits, which
      // VoiceOver still carries in the scrubber's value.
      ViewThatFits(in: .horizontal) {
        Text(line.full)
        Text(line.short)
        Color.clear.frame(width: 0, height: 0)
      }
      .transition(transition)
    case .remaining(let label):
      Text(label).transition(transition)
    case nil:
      EmptyView()
    }
  }
}

/// Where the ad skip receipt shares the readout row with the clocks.
enum PlaybackTimelineReadoutLayout {
  /// The pill draws only in a slot it can be tapped in, and never over a scrub.
  static func drawsReceipt(hasReceipt: Bool, isScrubbing: Bool, slotWidth: CGFloat) -> Bool {
    hasReceipt && !isScrubbing && slotWidth >= WhirrMetric.minimumTouchTarget
  }

  /// The centre line gives way to the pill.
  static func hidesCentreLine(hasReceipt: Bool, isScrubbing: Bool, slotWidth: CGFloat) -> Bool {
    drawsReceipt(hasReceipt: hasReceipt, isScrubbing: isScrubbing, slotWidth: slotWidth)
  }

  /// The widest each clock may draw: unlimited, except that with a receipt to show each gives up
  /// enough of the row for an Undo-only pill even with hour-long clocks at large type sizes.
  static func clockLimit(rowWidth: CGFloat, reservesReceipt: Bool) -> CGFloat? {
    guard reservesReceipt, rowWidth > 0 else { return nil }
    return max(0, (rowWidth - AdSkipReceiptCapsule.undoOnlyWidth) / 2 - WhirrSpacing.xSmall)
  }
}
