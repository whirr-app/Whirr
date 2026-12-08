import AppModel
import Foundation
import Testing

@Suite("Tip prompt")
struct TipPromptPresentationTests {
  private typealias Inputs = TipPromptPresentation.Inputs

  private static let hour = 3600.0

  /// Past the floor, store open, nothing answered, nothing saved.
  private static let quiet = Inputs(
    timeSaved: .zero, daysSinceFirstSeen: 10, firstAnswered: false, secondAnswered: false,
    finished: false, isStoreAvailable: true)

  private func stage(_ change: (inout Inputs) -> Void) -> TipPromptStage {
    var inputs = Self.quiet
    change(&inputs)
    return TipPromptPresentation.stage(for: inputs)
  }

  @Test("nothing saved and only days in use below the first arm shows nothing")
  func quietShowsNothing() {
    #expect(stage { _ in } == .none)
  }

  @Test("the first card follows an hour of ads skipped")
  func firstOnAds() {
    #expect(stage { $0.timeSaved.ads = Self.hour - 1 } == .none)
    #expect(stage { $0.timeSaved.ads = Self.hour } == .first)
  }

  @Test("the first card follows five hours saved in total, from any source")
  func firstOnTotal() {
    #expect(stage { $0.timeSaved = .init(ads: 0, silence: Self.hour, speed: 3.9 * Self.hour) } == .none)
    #expect(stage { $0.timeSaved = .init(ads: 0, silence: Self.hour, speed: 4 * Self.hour) } == .first)
  }

  @Test("the first card follows thirty days in use, for a listener who saves nothing")
  func firstOnDaysInUse() {
    #expect(stage { $0.daysSinceFirstSeen = 29 } == .none)
    #expect(stage { $0.daysSinceFirstSeen = 30 } == .first)
  }

  @Test("no card shows inside the first week, however much was saved")
  func floor() {
    #expect(
      stage {
        $0.daysSinceFirstSeen = 6
        $0.timeSaved.ads = 10 * Self.hour
      } == .none)
    #expect(
      stage {
        $0.daysSinceFirstSeen = 7
        $0.timeSaved.ads = 10 * Self.hour
      } == .first)
  }

  @Test("an answered first card waits for the second thresholds")
  func secondThresholds() {
    func second(_ change: (inout Inputs) -> Void) -> TipPromptStage {
      stage {
        $0.firstAnswered = true
        change(&$0)
      }
    }
    #expect(second { $0.timeSaved.ads = 4.9 * Self.hour } == .none)
    #expect(second { $0.timeSaved.ads = 5 * Self.hour } == .second)
    #expect(second { $0.timeSaved.speed = 20 * Self.hour } == .second)
    #expect(second { $0.daysSinceFirstSeen = 119 } == .none)
    #expect(second { $0.daysSinceFirstSeen = 120 } == .second)
  }

  @Test("there is never a third card")
  func neverThird() {
    #expect(
      stage {
        $0.firstAnswered = true
        $0.secondAnswered = true
        $0.timeSaved.ads = 100 * Self.hour
        $0.daysSinceFirstSeen = 400
      } == .none)
  }

  @Test("finished, by a tip or Don't Ask Again, shows nothing")
  func finishedShowsNothing() {
    #expect(
      stage {
        $0.finished = true
        $0.timeSaved.ads = 100 * Self.hour
      } == .none)
  }

  @Test("a store that cannot sell shows nothing, because the card could not be acted on")
  func storeUnavailable() {
    #expect(
      stage {
        $0.isStoreAvailable = false
        $0.timeSaved.ads = 100 * Self.hour
      } == .none)
  }

  @Test("days in use count whole calendar days from first seen, never below zero")
  func daysInUse() {
    let calendar = Calendar(identifier: .gregorian)
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let later = calendar.date(byAdding: .day, value: 8, to: start)!
    #expect(TipPromptPresentation.daysInUse(since: start, now: later, calendar: calendar) == 8)
    #expect(TipPromptPresentation.daysInUse(since: later, now: start, calendar: calendar) == 0)
    #expect(TipPromptPresentation.daysInUse(since: nil, now: start, calendar: calendar) == 0)
  }
}

@MainActor
@Suite("Tip prompt answers")
struct TipPromptAnswerTests {
  final class Marker: TipPromptMarking {
    var firstAnswered = false
    var secondAnswered = false
    var finished = false
    func markFirstAnswered() { firstAnswered = true }
    func markSecondAnswered() { secondAnswered = true }
    func markFinished() { finished = true }
  }

  @Test("Not Now on the first card leaves room for the second")
  func notNow() {
    let marker = Marker()
    TipPromptPresentation.apply(.notNow, at: .first, to: marker)
    #expect(marker.firstAnswered && marker.finished == false)
  }

  @Test("Leave a Tip answers the card it was on, whether or not a tip follows")
  func leaveTip() {
    let marker = Marker()
    TipPromptPresentation.apply(.leaveTip, at: .first, to: marker)
    #expect(marker.firstAnswered && marker.finished == false)
  }

  @Test("Don't Ask Again ends the prompt for good")
  func dontAskAgain() {
    let marker = Marker()
    TipPromptPresentation.apply(.dontAskAgain, at: .first, to: marker)
    #expect(marker.firstAnswered && marker.finished)
  }

  @Test("any answer to the second card ends the prompt")
  func secondEnds() {
    for answer in [TipPromptAnswer.leaveTip, .notNow] {
      let marker = Marker()
      marker.firstAnswered = true
      TipPromptPresentation.apply(answer, at: .second, to: marker)
      #expect(marker.secondAnswered && marker.finished)
    }
  }

  @Test("an answer with no card showing changes nothing")
  func noneIsInert() {
    let marker = Marker()
    TipPromptPresentation.apply(.dontAskAgain, at: .none, to: marker)
    #expect(marker.firstAnswered == false && marker.finished == false)
  }
}

@Suite("Tip prompt copy")
struct TipPromptCopyTests {
  private static let hour = 3600.0

  @Test("ads lead the line when they are at least half the time saved")
  func adsLine() {
    let totals = TimeSavedTotals(ads: 3 * Self.hour + 12 * 60, silence: 600, speed: 600)
    #expect(TipPromptCopy.savedLine(totals) == "Whirr has skipped 3 hr 12 min of ads for you.")
  }

  @Test("the total leads when speed and silence saved more than ads")
  func totalLine() {
    let totals = TimeSavedTotals(ads: 600, silence: Self.hour, speed: 5 * Self.hour)
    #expect(TipPromptCopy.savedLine(totals) == "Whirr has saved you 6 hr 10 min of listening.")
  }

  @Test("under a minute saved, the card names no figure")
  func noFigure() {
    #expect(TipPromptCopy.savedLine(.zero) == nil)
    #expect(TipPromptCopy.savedLine(.init(ads: 0, silence: 30, speed: 29)) == nil)
  }

  @Test("the second card is worded as a return, not a repeat")
  func titles() {
    #expect(TipPromptCopy.title(for: .first) != TipPromptCopy.title(for: .second))
  }

  @Test("the goal states what tips are for")
  func goal() {
    #expect(TipPromptCopy.goal.contains("£79"))
  }
}
