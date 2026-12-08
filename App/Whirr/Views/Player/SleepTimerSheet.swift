import DesignSystem
import PlayerCore
import SwiftUI
import UIKit

/// The Custom Timer's compact height: the medium half where that holds the form, otherwise as
/// much of the form as the window has. A short window (an iPhone Duo panel, open or closed) halves
/// to well under the form, and a plain `.medium` clipped the wheel there.
nonisolated struct SleepTimerSheetDetent: CustomPresentationDetent {
  /// The form at the default text size: the bar, the segmented picker and the 216-point wheel,
  /// with room to spare. Larger text still scrolls, and `.large` stays a drag away.
  static let requiredHeight: CGFloat = 470

  static func height(maxDetentValue: CGFloat) -> CGFloat {
    let available = max(maxDetentValue, 0)
    return min(available, max(available / 2, requiredHeight))
  }

  static func height(in context: Context) -> CGFloat? {
    height(maxDetentValue: context.maxDetentValue)
  }
}

/// How far the Custom Timer's Chapters mode can count. Pure so it is pinned without a view.
nonisolated enum SleepTimerSheetChapters {
  /// The most chapters the stepper offers: this one plus every chapter after the first counted,
  /// or nil when the item has no chapters to count (a podcast, or a book without a chapter map).
  static func maximumChapters(chapters: PlaybackChapterMap?, position: Double, isEpisode: Bool)
    -> Int?
  {
    guard isEpisode == false, let chapters, chapters.chapters.isEmpty == false else { return nil }
    return chapters.chaptersAhead(from: position) + 1
  }

  /// The live item's count, or, for a cold launch's restored book that has not loaded yet, the
  /// count its stored chapters give at its saved position, as the menu's End of Chapter row does.
  /// `restored` is non-nil only while nothing is loaded, so it never shadows a live item.
  static func maximumChapters(
    live: PlaybackChapterMap?, livePosition: Double, isEpisode: Bool,
    restored: PlaybackChapterMap?, restoredPosition: () -> Double
  ) -> Int? {
    if let restored {
      return maximumChapters(chapters: restored, position: restoredPosition(), isEpisode: false)
    }
    return maximumChapters(chapters: live, position: livePosition, isEpisode: isEpisode)
  }
}

/// Native data-entry for a one-off timer. Presets and timer cancellation live in the player menu;
/// persistent shortcut configuration lives in Settings.
struct SleepTimerSheet: View {
  private enum Mode: String, CaseIterable {
    case duration = "Duration"
    case clockTime = "Clock Time"
    case chapters = "Chapters"
  }

  /// How many chapters the Chapters mode can count to; nil hides the mode.
  var maximumChapters: Int? = nil
  let onSet: (SleepTimerDuration) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var mode = Mode.duration
  @State private var hours = 0
  @State private var minutes = 30
  @State private var stopTime = Date.now.addingTimeInterval(30 * 60)
  @State private var chapterCount = 1
  /// Counts Start taps, so setting the timer is felt as a menu pick is (`ControlHaptics`).
  @State private var startTaps = 0

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Timer Type", selection: $mode) {
            ForEach(modes, id: \.self) { mode in
              Text(mode.rawValue).tag(mode)
            }
          }
          .pickerStyle(.segmented)
        }

        Section {
          switch mode {
          case .duration:
            durationPicker
          case .clockTime:
            clockTimePicker
          case .chapters:
            Stepper(
              "\(chapterCount) chapter\(chapterCount == 1 ? "" : "s")", value: $chapterCount,
              in: 1...max(1, maximumChapters ?? 1))
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Custom Timer")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) {
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Start") {
            startTaps &+= 1
            onSet(chosenDuration)
            dismiss()
          }
          // The sheet sits over the artwork-driven player, so confirmation uses the page's neutral,
          // not system blue or Settings navy. The fill is semantic because the sheet takes the
          // polarity of the page beneath; a literal white would be a white capsule on a white Form.
          //
          // No `role: .confirm`: its prominent styling fills system blue and ignores this `tint`.
          // The label states its own colour, since a prominent button paints it white whatever the
          // tint; on a `.primary` fill that is the background `.primary` is defined against.
          .buttonStyle(.glassProminent)
          .buttonBorderShape(.capsule)
          .tint(.primary)
          .foregroundStyle(Color(uiColor: .systemBackground))
          .disabled(mode != .chapters && secondsUntilStop <= 0)
        }
      }
    }
    // The wheels tick on their own; the segmented control and the stepper do not. Each trigger is
    // this sheet's own state, so only the listener's changes are felt.
    .sensoryFeedback(ControlHaptics.pick, trigger: mode)
    .sensoryFeedback(ControlHaptics.pick, trigger: chapterCount)
    .sensoryFeedback(ControlHaptics.pick, trigger: startTaps)
  }

  private var durationPicker: some View {
    HStack(spacing: 0) {
      Picker("Hours", selection: $hours) {
        ForEach(0...8, id: \.self) { value in
          Text("\(value) hr").tag(value)
        }
      }
      Picker("Minutes", selection: $minutes) {
        ForEach(0...59, id: \.self) { value in
          Text("\(value) min").tag(value)
        }
      }
    }
    .pickerStyle(.wheel)
  }

  private var modes: [Mode] {
    maximumChapters == nil ? [.duration, .clockTime] : Mode.allCases
  }

  private var clockTimePicker: some View {
    DatePicker(
      "Stop Playback At",
      selection: $stopTime,
      displayedComponents: .hourAndMinute
    )
    .datePickerStyle(.wheel)
  }

  /// A duration counts listening time; a clock time keeps to the clock, paused or not, as the
  /// summary promises.
  private var chosenDuration: SleepTimerDuration {
    switch mode {
    case .duration: .custom(seconds: secondsUntilStop)
    case .clockTime: .untilClockTime(secondsFromNow: secondsUntilStop)
    case .chapters: .endOfChapters(count: chapterCount)
    }
  }

  private var secondsUntilStop: Double {
    switch mode {
    case .duration, .chapters:
      return Double((hours * 60 + minutes) * 60)
    case .clockTime:
      let calendar = Calendar.current
      let components = calendar.dateComponents([.hour, .minute], from: stopTime)
      guard
        let nextStop = calendar.nextDate(
          after: Date.now,
          matching: components,
          matchingPolicy: .nextTime,
          direction: .forward
        )
      else { return 0 }
      return nextStop.timeIntervalSinceNow
    }
  }
}
