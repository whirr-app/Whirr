import Foundation
import Testing

@testable import WidgetProtocol

@Suite struct SleepTimerActivityTests {
  private typealias State = SleepTimerActivityAttributes.ContentState
  private let endsAt = Date(timeIntervalSinceReferenceDate: 815_001_800)

  @Test func runningCarriesAnEndTimeAndPausedDoesNot() throws {
    _ = try State(
      label: .countdown, isRunning: true, endsAt: endsAt, remainingSeconds: 1_800, canExtend: true,
      isFading: false)
    _ = try State(
      label: .countdown, isRunning: false, endsAt: nil, remainingSeconds: 1_800, canExtend: true,
      isFading: false)
    #expect(throws: WidgetProtocolError.invalidValue) {
      try State(
        label: .countdown, isRunning: true, endsAt: nil, remainingSeconds: 1_800, canExtend: true,
        isFading: false)
    }
    #expect(throws: WidgetProtocolError.invalidValue) {
      try State(
        label: .countdown, isRunning: false, endsAt: endsAt, remainingSeconds: 1_800,
        canExtend: true, isFading: false)
    }
  }

  /// End of chapter is fixed when the timer is set and end of item is stored the same way, so
  /// neither can be extended by a fixed amount, and neither fades on a countdown's schedule.
  @Test func onlyACountdownExtendsOrFades() throws {
    for label in [SleepTimerActivityLabel.endOfChapter, .endOfEpisode, .endOfBook] {
      _ = try State(
        label: label, isRunning: true, endsAt: endsAt, remainingSeconds: 600, canExtend: false,
        isFading: false)
      #expect(throws: WidgetProtocolError.invalidValue) {
        try State(
          label: label, isRunning: true, endsAt: endsAt, remainingSeconds: 600, canExtend: true,
          isFading: false)
      }
      #expect(throws: WidgetProtocolError.invalidValue) {
        try State(
          label: label, isRunning: true, endsAt: endsAt, remainingSeconds: 10, canExtend: false,
          isFading: true)
      }
    }
  }

  @Test func remainingTimeIsFiniteAndNonNegative() {
    for remaining in [-1, Double.nan, .infinity] {
      #expect(throws: WidgetProtocolError.invalidValue) {
        try State(
          label: .countdown, isRunning: false, endsAt: nil, remainingSeconds: remaining,
          canExtend: true, isFading: false)
      }
    }
  }

  /// ActivityKit encodes the state itself and caps it at 4 KB; decoding re-validates, so a state
  /// that could not have been built cannot be drawn either.
  @Test func stateRoundTripsWellInsideActivityKitsLimitAndRevalidates() throws {
    let state = try State(
      label: .endOfChapter, isRunning: true, endsAt: endsAt, remainingSeconds: 754.5,
      canExtend: false, isFading: false)
    let data = try JSONEncoder().encode(state)
    #expect(data.count < 512)
    #expect(try JSONDecoder().decode(State.self, from: data) == state)

    let text = try #require(String(data: data, encoding: .utf8))
    let tampered = text.replacingOccurrences(of: "\"canExtend\":false", with: "\"canExtend\":true")
    #expect(tampered != text)
    #expect(throws: WidgetProtocolError.invalidValue) {
      try JSONDecoder().decode(State.self, from: Data(tampered.utf8))
    }
  }

  /// An activity started by the build before chapter counts has no `chaptersLeft` key, and must
  /// still decode in the updated extension.
  @Test func aStateWithoutAChapterCountStillDecodes() throws {
    let old = #"{"label":"endOfChapter","isRunning":false,"remainingSeconds":60,"canExtend":false,"isFading":false}"#
    let state = try JSONDecoder().decode(State.self, from: Data(old.utf8))
    #expect(state.chaptersLeft == nil)
    #expect(state.hasEnded == false)
  }

  @Test func aChapterCountRoundTripsOnlyOnAChapterTimer() throws {
    let state = try State(
      label: .endOfChapter, isRunning: false, endsAt: nil, remainingSeconds: 60,
      canExtend: false, isFading: false, chaptersLeft: 3)
    #expect(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(state)) == state)
    #expect(throws: WidgetProtocolError.invalidValue) {
      try State(
        label: .countdown, isRunning: false, endsAt: nil, remainingSeconds: 60,
        canExtend: true, isFading: false, chaptersLeft: 2)
    }
    #expect(throws: WidgetProtocolError.invalidValue) {
      try State(
        label: .endOfChapter, isRunning: false, endsAt: nil, remainingSeconds: 60,
        canExtend: false, isFading: false, chaptersLeft: 0)
    }
  }

  // MARK: - A timer that has ended

  /// Kept on the Lock Screen after it stopped playback: frozen, with nothing left to extend.
  @Test func anEndedTimerRoundTripsAndIsNeverRunning() throws {
    let state = try State(
      label: .countdown, isRunning: false, endsAt: nil, remainingSeconds: 1_800,
      canExtend: false, isFading: false, hasEnded: true)
    #expect(try JSONDecoder().decode(State.self, from: JSONEncoder().encode(state)) == state)
    #expect(throws: WidgetProtocolError.invalidValue) {
      try State(
        label: .countdown, isRunning: true, endsAt: Date(timeIntervalSince1970: 100),
        remainingSeconds: 1_800, canExtend: false, isFading: false, hasEnded: true)
    }
    #expect(throws: WidgetProtocolError.invalidValue) {
      try State(
        label: .countdown, isRunning: false, endsAt: nil, remainingSeconds: 1_800,
        canExtend: true, isFading: false, hasEnded: true)
    }
  }
}
