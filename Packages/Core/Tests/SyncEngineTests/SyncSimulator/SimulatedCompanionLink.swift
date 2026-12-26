import Foundation
import WatchProtocol

/// What happens to the messages between the first phone and the Watch.
enum SimulatedLinkEvent: Sendable, Equatable {
  /// The next message sent either way meets this. One that nothing is said about is answered at once.
  case next(SimulatedMessageFate)
  /// Out of range of each other. Either can still have the server.
  case apart
  case together
}

enum SimulatedMessageFate: Sendable, Equatable {
  case lost
  /// The other side acts on it, and the answer comes after the asker has given up.
  case answeredLate
  /// It arrives this long after it was sent, when nobody waits for its answer.
  case delayed(seconds: Int)
}

/// The phone's and the Watch's halves of the link, and what is on its way between them.
///
/// The messages, their admission, their expiry and the choice of a start position are the app's. What each side
/// keeps, and when it asks, repeats `WatchPhoneHandoffAsker`, `WatchPhoneHandoffEndpoint`,
/// `WatchPendingProgressInbox`, `WatchPendingProgressStartGate`, `WatchCompanionRuntime.noteTakeover` and
/// `WatchPlaybackController+Handoff`. Change them together.
struct SimulatedCompanionLink {
  enum Side: Sendable { case phone, watch }

  /// What the Watch knows of the phone's player, from its last catalogue snapshot.
  struct PhoneSnapshot: Equatable {
    var book: SimulatedBook?
    var isPlaying = false
    var observedAt: Date

    /// `phoneReportsPlaying`: a snapshot older than five minutes says nothing about now.
    func isPlaying(at now: Date) -> Bool { isPlaying && now.timeIntervalSince(observedAt) <= 5 * 60 }
  }

  struct Delayed {
    let request: WatchHandoffRequest
    let to: Side
    let due: Date
  }

  /// Where a device's listener last was in a book.
  struct Heard {
    let place: Double
    let at: Date
    let kind: SimulatedMove.Kind
  }

  /// How long the Watch app stays reachable after its listener last used it, when it is not playing.
  /// Nothing that the phone sends wakes it after that; what it sent before still arrives.
  static let watchSleepsAfter: TimeInterval = 120
  static let sameTitleWait = 3
  static let pendingProgressWait = 2
  /// `askOnResume` does not repeat a start's own request.
  static let repeatWindow: TimeInterval = 15
  static let snapshotInterval: TimeInterval = 15

  var isApart = false
  var fates: [SimulatedMessageFate] = []
  var delayed: [Delayed] = []

  // MARK: The phone's half, which dies with its process except for the report it can read again

  var phoneResponder = WatchHandoffResponder()
  var playingReport: WatchPlayingReport?
  var pendingReport: WatchPendingProgressReport?
  var lastAskedAt: Date?
  /// One start asks the Watch two things at once. Which it hears first takes turns.
  var phoneStarts = 0

  // MARK: The Watch's half

  var watchResponder = WatchHandoffResponder()
  var phoneSnapshot: PhoneSnapshot?
  var reportSequence: UInt64 = 0
  var uploadsReported = 0
  var playingReportedAt: Date?
  var watchUsedAt: Date?

  // MARK: Sent, and waiting until the two are in range. Only the newest of each arrives.

  var sentPlayingReport: WatchPlayingReport?
  var sentPendingReport: WatchPendingProgressReport?
  var sentSnapshot: PhoneSnapshot?
  /// The last snapshot sent, delivered or not.
  var lastSnapshot: PhoneSnapshot?

  // MARK: What the rules need

  /// By book and then device.
  var heard: [Int: [Int: Heard]] = [:]
  /// By book.
  var playedTogether: [Int: Date] = [:]
  /// When Play last worked on each side.
  var played: [Side: Date] = [:]
  /// Set when a message of the current start met any fate but an answer.
  var isDisturbed = false

  func isWatchAwake(isPlaying: Bool, at now: Date) -> Bool {
    isPlaying || watchUsedAt.map { now.timeIntervalSince($0) < Self.watchSleepsAfter } == true
  }

  mutating func takeFate() -> SimulatedMessageFate? {
    guard fates.isEmpty == false else { return nil }
    isDisturbed = true
    return fates.removeFirst()
  }

  mutating func note(_ moves: [SimulatedMove], at now: Date) {
    for move in moves where move.medium == .listening {
      // The stock client is numbered below every device.
      heard[move.book.number, default: [:]][move.device ?? -1] = Heard(
        place: move.places.upperBound, at: now, kind: move.kind)
    }
  }

  mutating func phoneRelaunched() {
    phoneResponder = WatchHandoffResponder()
    pendingReport = nil
    lastAskedAt = nil
    played[.phone] = nil
  }

  mutating func watchRelaunched() {
    watchResponder = WatchHandoffResponder()
    playingReportedAt = nil
    played[.watch] = nil
  }

  /// Everyone stops and comes together, and nothing is on its way any more.
  mutating func settle() {
    isApart = false
    fates = []
    delayed = []
  }
}
