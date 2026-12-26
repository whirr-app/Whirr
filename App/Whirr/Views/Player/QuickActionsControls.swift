import AVFoundation
import AppModel
import Combine
import DesignSystem
import Persistence
import PlayerCore
import SwiftUI

/// Equatable on the visible menu presentation only, so playback position ticks do not rebuild
/// this subtree. The live sleep-timer text is isolated in `SleepTimerQuickActionLabel`.
struct QuickActionsControls: View, Equatable {
  @Environment(\.dynamicTypeSize) private var speedTypeSize
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let player: any PlaybackControlling
  let itemID: String
  let episodeID: String?
  /// The timer mode controls whether the native menu has a Turn Off action. Countdown seconds are
  /// read by the label leaf so they cannot invalidate this menu source.
  let sleepTimerMode: PlayerQuickActionsSleepTimerMode
  let rate: Double
  /// Whether this title has a saved speed. Keep this in `==` so the menu's Use Default Speed
  /// action updates even when saving or clearing an override leaves the effective rate unchanged.
  let hasRateOverride: Bool
  /// The rate a Focus is playing this title at, or nil. In `==` so the card's header follows a
  /// Focus turning on or off even when the rate it plays is unchanged.
  var focusRate: Double? = nil
  /// The item-boundary option offered for the matching live item: chapters for books with a
  /// chapter map, and the episode boundary for podcasts.
  let sleepTimerCompletion: SleepTimerMenuPresentation.Completion?
  let encodedRatePresets: String
  let encodedTimerPresets: String
  /// A cold launch's restored book's stored chapters, nil once it loads or for any other item. In
  /// `identity` so the chapter row's stop time is worked out again when they arrive.
  var restoredChapters: PlaybackChapterMap? = nil
  /// Loads the restored book paused, so an End of Chapter timer has an engine to run on.
  var loadRestoredBook: () async -> Bool = { false }
  /// The restored book's saved position. A closure, not a value, so it is read in the refresh
  /// task rather than in `body`.
  var restoredPosition: () -> Double = { 0 }
  @Binding var isShowingSleepTimer: Bool
  @Binding var isShowingUpNext: Bool
  /// Pins a preset to this title through the rate coordinator. Never `player.send` directly: a raw
  /// `.setRate` changes the audio without durably recording anything, so the pin would not survive
  /// the session and the lock screen would disagree with the menu.
  let onSelectRate: (Double) -> Void
  let onClearRateOverride: () -> Void

  /// View-local presentation state. Not part of `identity`: `@State` survives the equatable gate,
  /// and opening the card must not depend on the parent rebuilding this row.
  @State private var isShowingSpeedCard = false
  @State private var opensCustomSpeedAfterCard = false
  @State private var customSpeed = CustomSpeedPrompt()
  /// Counts the listener's own picks, so a timer that ends or a remote rate change is not felt:
  /// see `ControlHaptics`.
  @State private var pickTaps = 0
  /// The sleep-timer rows' stop times, refreshed once a minute by `refreshStopTimes`. View state
  /// rather than part of `identity`: the playhead it is read from must not gate this subtree.
  @State private var stopTimes = SleepTimerMenuPresentation.StopTimeSnapshot(now: .now)

  /// Everything the visible menus are built from, and nothing else. A separate value so the gate
  /// can be tested without constructing the view (which needs the whole shell's models). It
  /// decides what invalidates this subtree. The playhead is absent so position ticks do not
  /// rebuild native menu sources.
  struct Identity: Equatable {
    let itemID: String
    let episodeID: String?
    let sleepTimerMode: PlayerQuickActionsSleepTimerMode
    let rate: Double
    let hasRateOverride: Bool
    var focusRate: Double? = nil
    let sleepTimerCompletion: SleepTimerMenuPresentation.Completion?
    let encodedRatePresets: String
    let encodedTimerPresets: String
    var restoredChapters: PlaybackChapterMap? = nil
    /// Drives the Up Next action's selected state and spoken name while the queue is inline.
    var isUpNextShown = false
  }

  var identity: Identity {
    Identity(
      itemID: itemID, episodeID: episodeID,
      sleepTimerMode: sleepTimerMode, rate: rate, hasRateOverride: hasRateOverride,
      focusRate: focusRate, sleepTimerCompletion: sleepTimerCompletion,
      encodedRatePresets: encodedRatePresets, encodedTimerPresets: encodedTimerPresets,
      restoredChapters: restoredChapters, isUpNextShown: isShowingUpNext)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.identity == rhs.identity
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("QuickActionsControls")
    #endif
    HStack(spacing: WhirrSpacing.small) {
      sleepTimerMenu(completion: sleepTimerCompletion)
        .accessibilityIdentifier(PlayerAccessibilityID.expandedSleepTimer)
        // Rate is in the id because it moves every stop time worked out in listening time.
        .task(
          id: StopTimesKey(
            completion: sleepTimerCompletion, itemID: itemID, rate: rate,
            isRestored: restoredChapters != nil)
        ) {
          await refreshStopTimes(completion: sleepTimerCompletion)
        }

      playbackRateMenu(rate: rate)
        .accessibilityLabel("Playback speed")
        .accessibilityValue(PlaybackRatePresetConfiguration.spokenRate(rate))
        .accessibilityIdentifier(PlayerAccessibilityID.expandedRate)

      AudioRouteQuickAction()
        .accessibilityIdentifier(PlayerAccessibilityID.expandedAudioRoute)

      // Shown for both media types. Shows the queue without navigating or collapsing the player:
      // inline when the page has room, otherwise in a sheet.
      Button {
        InlineUpNextPresentation.toggle(&isShowingUpNext)
      } label: {
        QuickActionLabel(
          systemImage: ListeningQueueSheetPresentation.upNextSymbol,
          isSelected: isShowingUpNext)
      }
      .accessibilityLabel(
        isShowingUpNext
          ? InlineUpNextPresentation.hideLabel : ListeningQueueSheetPresentation.upNextLabel
      )
      .accessibilityHint(
        isShowingUpNext
          ? InlineUpNextPresentation.hideHint : ListeningQueueSheetPresentation.upNextHint
      )
      .accessibilityAddTraits(isShowingUpNext ? .isSelected : [])
      .accessibilityIdentifier(PlayerAccessibilityID.expandedUpNext)
    }
    .buttonStyle(.plain)
    .sensoryFeedback(ControlHaptics.pick, trigger: pickTaps)
  }

  private func playbackRateMenu(rate: Double) -> some View {
    Button {
      isShowingSpeedCard = true
    } label: {
      QuickActionLabel(
        title: PlaybackRatePresetConfiguration.activeDisplay(rate),
        systemImage: "speedometer")
    }
    .popover(isPresented: $isShowingSpeedCard) {
      PlaybackRateSpeedCard(
        kind: PlaybackRateScopePresentation.Kind.resolve(episodeID: episodeID),
        rate: rate,
        encodedPresets: encodedRatePresets,
        hasRateOverride: hasRateOverride,
        focusRate: focusRate,
        onSelectRate: { rate in
          pickTaps &+= 1
          onSelectRate(rate)
        },
        onClearRateOverride: onClearRateOverride,
        onCustomSpeed: {
          opensCustomSpeedAfterCard = true
          isShowingSpeedCard = false
        },
        showItemID: episodeID == nil ? nil : itemID
      )
      .presentationCompactAdaptation(speedTypeSize >= .xxLarge ? .sheet : .popover)
      // The alert waits until the card has gone: presenting it while the popover is still
      // dismissing is dropped by UIKit, so Custom Speed would close the card and open nothing.
      .onDisappear {
        guard opensCustomSpeedAfterCard else { return }
        opensCustomSpeedAfterCard = false
        customSpeed.open(currentRate: rate)
      }
    }
    .customSpeedAlert($customSpeed) { rate in
      pickTaps &+= 1
      onSelectRate(rate)
    }
  }

  private func sleepTimerMenu(completion: SleepTimerMenuPresentation.Completion?) -> some View {
    let isActive = sleepTimerMode != .off
    // Read here, in `body`, and handed to the rows. A `Menu` builds its content lazily, outside
    // this view's dependency tracking, so a read made only inside it never refreshes the rows.
    let stopTimes = stopTimes
    let options = SleepTimerMenuPresentation.options(
      encodedPresets: encodedTimerPresets, completion: completion)

    let selection = SleepTimerMenuPresentation.selectionID(
      mode: sleepTimerMode, completion: completion)

    return Menu {
      // Buttons, not `Toggle`s: a menu toggle's checkmark takes a leading column of its own, which
      // shifts every row right the moment a timer is set. The option in force instead swaps its
      // glyph for a checkmark in the icon column the rows already share. The checkmark follows
      // the timer that is running (`selection`), not the tap that asked for it.
      Section {
        ForEach(options) { option in
          Button {
            pickTaps &+= 1
            setSleepTimer(option)
          } label: {
            sleepTimerRow(option, stopTimes: stopTimes, isSelected: selection == option.id)
          }
          .accessibilityAddTraits(selection == option.id ? .isSelected : [])
        }
      }

      Section {
        if SleepTimerMenuPresentation.offersExtension(for: sleepTimerMode) {
          Button("Add 15 Minutes", systemImage: "plus") {
            pickTaps &+= 1
            player.send(.extendSleepTimer(by: SleepTimerMenuPresentation.extensionSeconds))
          }
        }

        Button("Custom Timer…", systemImage: "slider.horizontal.3") {
          isShowingSleepTimer = true
        }
      }

      // Last and on its own, so the one action that ends the timer is never between two that
      // set it.
      if isActive {
        Section {
          Button("Turn Off", systemImage: "xmark", role: .destructive) {
            pickTaps &+= 1
            player.send(.setSleepTimer(.off))
          }
        }
      }
    } label: {
      SleepTimerQuickActionLabel(
        player: player,
        completion: episodeID == nil ? .chapter : .episode)
    }
    .menuStyle(.button)
    // Declared order, top to bottom, even when the menu opens upward from the bottom of the
    // player: the system's default would put the item boundary last, furthest from the thumb.
    .menuOrder(.fixed)
    .accessibilityLabel("Sleep timer")
  }

  /// A native menu row: title, subtitle, icon. The menu reads the second `Text` as the subtitle
  /// only when the three are direct siblings, not wrapped in a `Label`.
  private func sleepTimerRow(
    _ option: SleepTimerMenuPresentation.Option,
    stopTimes: SleepTimerMenuPresentation.StopTimeSnapshot,
    isSelected: Bool
  ) -> some View {
    let stopDate = SleepTimerMenuPresentation.stopDate(for: option, snapshot: stopTimes)
    let time = stopDate?.formatted(date: .omitted, time: .shortened)
    let title = SleepTimerMenuPresentation.title(for: option)
    var subtitle = time.map { "Until \($0)" }
    if case .endOf = option, let chapter = stopTimes.boundary?.title, chapter.isEmpty == false {
      subtitle = time.map { "\(chapter) · until \($0)" } ?? chapter
    }
    return Group {
      Text(title)
      if let subtitle { Text(subtitle) }
      if isSelected {
        Image(systemName: "checkmark")
      } else if let symbol = SleepTimerMenuPresentation.symbol(for: option) {
        Image(systemName: symbol)
      } else if let stopDate {
        SleepTimerClockGlyph.image(at: stopDate)
      }
    }
  }

  /// A boundary timer needs a loaded item to measure from, so a restored book is loaded paused
  /// first. Once loaded, the row's identity changes and the live chapter map takes over.
  private func setSleepTimer(_ option: SleepTimerMenuPresentation.Option) {
    let duration = SleepTimerMenuPresentation.duration(for: option)
    let isBoundary =
      switch option {
      case .endOf: true
      case .minutes: false
      }
    guard isBoundary, restoredChapters != nil else {
      player.send(.setSleepTimer(duration))
      return
    }
    Task {
      guard await loadRestoredBook() else { return }
      player.send(.setSleepTimer(duration))
    }
  }

  /// Reads the playhead in a task, never in `body`, then sleeps to the next minute. Observation
  /// does not track reads made here, so position ticks cannot rebuild the menu.
  private func refreshStopTimes(completion: SleepTimerMenuPresentation.Completion?) async {
    while Task.isCancelled == false {
      let now = Date.now
      stopTimes = SleepTimerMenuPresentation.StopTimeSnapshot(
        now: now, boundary: currentBoundary(completion: completion))
      // A boundary that is offered but not yet describable means the item is still loading:
      // look again shortly rather than leaving the row without its time for up to a minute.
      if completion != nil, stopTimes.boundary == nil {
        try? await Task.sleep(for: .seconds(1))
        continue
      }
      let intoMinute = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
      try? await Task.sleep(for: .seconds(60 - intoMinute))
    }
  }
}

extension QuickActionsControls {
  /// The live session's boundary, or, for a restored book not yet loaded, the one its stored
  /// chapters give at its saved position and this title's rate.
  func currentBoundary(
    completion: SleepTimerMenuPresentation.Completion?
  ) -> SleepTimerMenuPresentation.Boundary? {
    if let restoredChapters {
      let position = restoredPosition()
      return SleepTimerMenuPresentation.boundary(
        completion: completion, position: position, rate: rate,
        chapter: SleepTimerMenuPresentation.stoppingChapter(in: restoredChapters, at: position),
        itemEnd: restoredChapters.chapters.last?.end)
    }
    let state = player.state
    return SleepTimerMenuPresentation.boundary(
      completion: completion, position: state.globalPosition, rate: state.rate,
      chapter: state.item.flatMap {
        SleepTimerMenuPresentation.stoppingChapter(in: $0.chapters, at: state.globalPosition)
      },
      itemEnd: state.item?.timeline.totalDuration)
  }
}

/// Owns the live audio-route read so changing headphones or an AirPlay destination invalidates
/// only this slot, not the equatable menu row around it. The system route picker remains the full
/// tap target; Whirr supplies the glyph and readout above it, because `AVRoutePickerView`'s own
/// artwork is the same AirPlay mark whatever the route happens to be.
private struct AudioRouteQuickAction: View {
  @State private var display = AudioRoutePresentation.currentDisplay()
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    // An overlay, not a `ZStack` layer: `AVRoutePickerView` reports no intrinsic size, so as an
    // independent layer it is height-flexible and swallows the proposal's height, growing this
    // slot and the player chrome (instead of measuring 54pt like its siblings) and pinning the
    // artwork to `minimumCoverSize`. An overlay is sized by the label beneath, so the picker keeps
    // the row's height and stays the full tap target at every Dynamic Type size.
    QuickActionLabel(title: display.label, systemImage: display.symbol)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .overlay { AudioRoutePicker(spokenRoute: display.spokenRoute) }
      .frame(maxWidth: .infinity, minHeight: PlayerMetric.quickActionMinHeight)
      .onReceive(
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
      ) { _ in
        display = AudioRoutePresentation.currentDisplay()
      }
      // Headphones can be swapped from Control Center while Whirr is suspended, and the route
      // change notification is missed, so refresh when the player appears.
      .onAppear { display = AudioRoutePresentation.currentDisplay() }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .active else { return }
        display = AudioRoutePresentation.currentDisplay()
      }
  }
}

/// What restarts the stop-time refresh: anything that moves every row's time at once.
private struct StopTimesKey: Equatable {
  let completion: SleepTimerMenuPresentation.Completion?
  let itemID: String
  let rate: Double
  let isRestored: Bool
}

/// The only quick-action leaf that reads the live timer value. Its parent menu reads only the
/// stable timer mode, so countdown ticks update this label without rebuilding native menu sources.
private struct SleepTimerQuickActionLabel: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let player: any PlaybackControlling
  let completion: SleepTimerMenuPresentation.Completion

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("SleepTimerQuickActionLabel")
    #endif
    let timer = player.quickActionsSleepTimer
    let label = SleepTimerMenuPresentation.activeLabel(for: timer, completion: completion)
    QuickActionLabel(
      title: label.compact, systemImage: "moon.zzz",
      // A boundary timer has no fraction to draw, so its ring is drawn full: the glyph still says
      // a timer is running before the caption is read. Not the toggled plate, which is wider
      // than the glyph's line and runs into the caption beneath.
      progress: timer.fractionRemaining ?? (timer.mode == .off ? nil : 1)
    )
    // The spoken form, not the drawn one: without it "13:59" is a number with no unit and no
    // subject.
    .accessibilityValue(label.accessible ?? "Off")
  }
}

/// Sized from `PlayerMetric.quickAction*` rather than the bare touch-target floor: at footnote size
/// on a 44pt row they read as a caption strip under the transport, not as quick actions.
private struct QuickActionLabel: View {
  let title: String?
  let systemImage: String
  /// A filled plate behind the glyph, for an action that is showing what it toggles.
  let isSelected: Bool
  /// A ring around the glyph showing how much of something is left, 1 when full; nil for none.
  let progress: Double?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    title: String? = nil, systemImage: String, isSelected: Bool = false, progress: Double? = nil
  ) {
    self.title = title
    self.systemImage = systemImage
    self.isSelected = isSelected
    self.progress = progress
  }

  var body: some View {
    let layoutValues = PlayerQuickActionLayoutValues.resolve(
      isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)

    return VStack(spacing: PlayerMetric.quickActionLabelSpacing) {
      Image(systemName: systemImage)
        .font(
          .system(
            size: PlayerMetric.quickActionSymbolSize,
            weight: PlayerMetric.quickActionSymbolWeight)
        )
        .contentTransition(PlayerMotion.symbolSwapTransition(reduceMotion: reduceMotion))
        // Hidden, not removed, under a ring: the glyph keeps setting the line's height, so the
        // ring sits inside the slot every sibling has and never reaches the caption below.
        .opacity(progress == nil ? 1 : 0)
        .background {
          // Square on the glyph's longer side, so a wide symbol still sits inside a true circle.
          Circle()
            .fill(.primary.opacity(isSelected ? 0.16 : 0))
            .aspectRatio(1, contentMode: .fill)
            .padding(-8)
        }
        .overlay {
          if let progress {
            ProgressRing(fraction: progress)
              .frame(
                width: PlayerMetric.quickActionSymbolSize + 2,
                height: PlayerMetric.quickActionSymbolSize + 2
              )
              .overlay {
                Image(systemName: "moon.fill")
                  .font(.system(size: PlayerMetric.quickActionSymbolSize * 0.65, weight: .medium))
              }
              .transition(.opacity)
          }
        }
        .accessibilityHidden(true)
      quickActionText(
        title: PlayerQuickActionLayoutValues.labelLine(for: title), layoutValues: layoutValues
      )
      .contentTransition(PlayerMotion.numericReadoutTransition(reduceMotion: reduceMotion))
    }
    .frame(maxWidth: .infinity, minHeight: layoutValues.minimumHeight)
    .padding(.horizontal, WhirrSpacing.xSmall)
    .contentShape(Rectangle())
    // Scoped to this label. Each slot's glyph and readout are fixed-height lines, so a speed
    // change, a ticking countdown, a new route, or the Up Next plate never resizes the chrome.
    .animation(PlayerMotion.readoutSwapAnimation(reduceMotion: reduceMotion), value: title)
    .animation(PlayerMotion.readoutSwapAnimation(reduceMotion: reduceMotion), value: systemImage)
    .animation(PlayerMotion.readoutSwapAnimation(reduceMotion: reduceMotion), value: isSelected)
    .animation(
      PlayerMotion.readoutSwapAnimation(reduceMotion: reduceMotion), value: progress == nil)
  }

  @ViewBuilder
  private func quickActionText(
    title: String, layoutValues: PlayerQuickActionLayoutValues
  ) -> some View {
    if let minimumScaleFactor = layoutValues.minimumScaleFactor {
      quickActionTextBase(title: title, layoutValues: layoutValues)
        .minimumScaleFactor(minimumScaleFactor)
    } else {
      quickActionTextBase(title: title, layoutValues: layoutValues)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func quickActionTextBase(
    title: String, layoutValues: PlayerQuickActionLayoutValues
  ) -> some View {
    // Full-strength primary ink keeps the canvas's 4.5:1 contrast on these small readouts in
    // light and dark. Monospaced digits stop the ticking timer reflowing the row.
    Text(title)
      .font(PlayerMetric.quickActionLabelType.font)
      .foregroundStyle(.primary)
      .lineLimit(layoutValues.labelLineLimit)
      .monospacedDigit()
  }
}

/// A countdown's remaining share drawn as an arc from twelve o'clock, over a faint full track.
/// Primary ink keeps the timer consistent with the other controls across artwork changes.
private struct ProgressRing: View {
  let fraction: Double

  var body: some View {
    let style = StrokeStyle(lineWidth: 1.45, lineCap: .round)
    ZStack {
      Circle().stroke(.primary.opacity(0.22), style: style)
      Circle()
        .trim(from: 0, to: min(1, max(0, fraction)))
        .stroke(.primary, style: style)
        .rotationEffect(.degrees(-90))
        // Follow existing timer ticks without inheriting the caption's animation on every second.
        .animation(nil, value: fraction)
    }
  }
}
