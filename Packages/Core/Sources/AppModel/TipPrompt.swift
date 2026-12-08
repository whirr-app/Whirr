import Foundation

/// Which tip card Home shows, if any. There is never a third.
public enum TipPromptStage: Sendable, Equatable {
  case none
  case first
  case second
}

/// The listener's answer to a tip card.
public enum TipPromptAnswer: Sendable, Equatable {
  /// Opened the Tip Jar. Answers the card whether or not a tip follows.
  case leaveTip
  /// "Not Now" on the first card, "No Thanks" on the second.
  case notNow
  /// Ends the prompt for good. Only the first card offers it; the second ends it anyway.
  case dontAskAgain
}

/// What the tip prompt has been told. Each fact is write-once: it only ever becomes true, because
/// iCloud settings sync lets a cloud value win at launch and a counter could fall back.
@MainActor
public protocol TipPromptMarking: AnyObject {
  var firstAnswered: Bool { get }
  var secondAnswered: Bool { get }
  /// Set by a tip, by Don't Ask Again, and by any answer to the second card.
  var finished: Bool { get }
  func markFirstAnswered()
  func markSecondAnswered()
  func markFinished()
}

/// The Home tip card: at most twice, only once Whirr has saved the listener real time or been in
/// use for weeks, and never before the first week.
public enum TipPromptPresentation {
  public struct Thresholds: Sendable, Equatable {
    public var adsSeconds: Double
    public var totalSeconds: Double
    public var daysInUse: Int
  }

  public static let first = Thresholds(adsSeconds: 3600, totalSeconds: 5 * 3600, daysInUse: 30)
  public static let second = Thresholds(
    adsSeconds: 5 * 3600, totalSeconds: 20 * 3600, daysInUse: 120)
  /// No card inside the first week, so a weekend binge at 2× is not asked on day two.
  public static let floorDays = 7

  public struct Inputs: Sendable, Equatable {
    /// Every device's time saved. A store not yet built reads as `.zero`.
    public var timeSaved: TimeSavedTotals
    public var daysSinceFirstSeen: Int
    public var firstAnswered: Bool
    public var secondAnswered: Bool
    public var finished: Bool
    /// Products loaded and the device allowed to pay. A card that cannot sell is not shown.
    public var isStoreAvailable: Bool

    public init(
      timeSaved: TimeSavedTotals, daysSinceFirstSeen: Int, firstAnswered: Bool,
      secondAnswered: Bool, finished: Bool, isStoreAvailable: Bool
    ) {
      self.timeSaved = timeSaved
      self.daysSinceFirstSeen = daysSinceFirstSeen
      self.firstAnswered = firstAnswered
      self.secondAnswered = secondAnswered
      self.finished = finished
      self.isStoreAvailable = isStoreAvailable
    }
  }

  public static func stage(for inputs: Inputs) -> TipPromptStage {
    guard inputs.finished == false, inputs.isStoreAvailable,
      inputs.daysSinceFirstSeen >= floorDays
    else { return .none }
    if inputs.firstAnswered == false {
      return isMet(first, by: inputs) ? .first : .none
    }
    if inputs.secondAnswered == false {
      return isMet(second, by: inputs) ? .second : .none
    }
    return .none
  }

  private static func isMet(_ thresholds: Thresholds, by inputs: Inputs) -> Bool {
    inputs.timeSaved.ads >= thresholds.adsSeconds
      || inputs.timeSaved.total >= thresholds.totalSeconds
      || inputs.daysSinceFirstSeen >= thresholds.daysInUse
  }

  /// Whole calendar days from first seen to now; zero when unknown or in the future.
  public static func daysInUse(since firstSeen: Date?, now: Date, calendar: Calendar) -> Int {
    guard let firstSeen else { return 0 }
    let days = calendar.dateComponents(
      [.day], from: calendar.startOfDay(for: firstSeen), to: calendar.startOfDay(for: now)
    ).day
    return max(0, days ?? 0)
  }

  /// Records an answer. Every answer is final for the card it was given on.
  @MainActor
  public static func apply(
    _ answer: TipPromptAnswer, at stage: TipPromptStage, to marking: any TipPromptMarking
  ) {
    switch stage {
    case .none:
      return
    case .first:
      marking.markFirstAnswered()
      if answer == .dontAskAgain { marking.markFinished() }
    case .second:
      marking.markSecondAnswered()
      marking.markFinished()
    }
  }
}

public enum TipPromptCopy {
  public static func title(for stage: TipPromptStage) -> String {
    stage == .second ? "Still enjoying Whirr?" : "Enjoying Whirr?"
  }

  /// Names ads when they are at least half the time saved, the total otherwise, and nothing under
  /// a minute: a listener reached by days in use alone is not shown a zero.
  public static func savedLine(_ totals: TimeSavedTotals) -> String? {
    guard totals.total >= 60 else { return nil }
    if totals.ads >= 60, totals.ads * 2 >= totals.total {
      return "Whirr has skipped \(ListeningStatsSummary.durationText(seconds: totals.ads)) of ads for you."
    }
    return "Whirr has saved you \(ListeningStatsSummary.durationText(seconds: totals.total)) of listening."
  }

  public static let goal =
    "Whirr costs about £79 a year to keep on the App Store. Tips go towards that."
  public static let leaveTip = "Leave a Tip"
  public static let notNow = "Not Now"
  public static let noThanks = "No Thanks"
  public static let dontAskAgain = "Don't Ask Again"
}

public enum TipJarCopy {
  public static let title = "Tip Jar"
  public static let rowDetail = "Help cover Whirr's App Store fee"
  public static let note =
    "Whirr is free, with no ads and no subscription. It costs about £79 a year to keep on the App "
    + "Store, and tips go towards that. They unlock nothing. Everything in Whirr is already yours."
  public static let pending = "Your tip is waiting for approval."
  public static let unavailable = "Tips aren't available right now."
  public static let testFlight = "TestFlight: tips here are test purchases and aren't charged."
  public static let statsLink = "Leave a tip"
}
