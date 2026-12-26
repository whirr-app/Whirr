import Foundation
import TestSupport

@testable import SyncEngine

/// One step of a history. Every step is safe in any state, so any subset of a history is one too: a
/// step that the app would not offer at that moment does nothing and is counted.
enum AccountEvent: Sendable, Equatable {
  typealias Hold = SimulatedAccountOperation.Hold

  case signIn(SimulatedUser)
  case listen
  case send(hold: Hold?)
  case read(hold: Hold?)
  /// Lets go of a held request, counted from the oldest.
  case answer(Int)
  case signInAgain(asOther: Bool)
  /// `cutAfter` kills the app once that step of the removal is recorded.
  case signOut(hold: Hold?, cutAfter: AccountRemovalCoordinator.Step?)
  case kill
  case launch
  case wait(minutes: Int)
  /// The server's side.
  case expireAccess
  case endLogins
  case renewalDown(Bool)
}

struct AccountScenario: Sendable, Equatable {
  var events: [AccountEvent]

  init(events: [AccountEvent]) { self.events = events }

  /// As Swift source, to paste into a regression test.
  var source: String {
    let names = [
      "SyncEngineTests.", "SyncEngine.", "SimulatedAccountOperation.", "AccountEvent.", "Hold.Moment",
      "AccountRemovalCoordinator.Step", "SimulatedUser", "SimulatedAccountRoute",
    ]
    return "AccountScenario(events: [\n"
      + events.map { event in
        let text = names.reduce("\(event)") { $0.replacingOccurrences(of: $1, with: "") }
        return "  ."
          + text.replacingOccurrences(of: "Optional(", with: "(")
          .replacingOccurrences(of: "Hold(route", with: ".init(route") + ",\n"
      }.joined() + "])"
  }

  /// The whole history, chosen before the run starts. Nothing is random while it runs.
  init(seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    let count = Int.random(in: 6...18, using: &random)
    events = [.signIn(Self.user(&random))]
    while events.count < count { events += Self.steps(&random) }
  }

  private static func user(_ random: inout SeededGenerator) -> SimulatedUser {
    Bool.random(using: &random) ? .alice : .bob
  }

  /// One step, or a few that belong together.
  private static func steps(_ random: inout SeededGenerator) -> [AccountEvent] {
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<36: overlap(&random)
    case 36..<48: [.listen]
    case 48..<56: [.send(hold: nil)]
    case 56..<59: [.read(hold: nil)]
    case 59..<68: [.answer(Int.random(in: 0..<3, using: &random))]
    case 68..<72: [.expireAccess]
    case 72..<76: [.endLogins]
    case 76..<79: [.renewalDown(true), .send(hold: nil)]
    case 79..<82: [.renewalDown(false)]
    case 82..<88: [.wait(minutes: [45, 180].randomElement(using: &random)!)]
    default: replacement(&random)
    }
  }

  /// A request that is on its way while something else happens to the sign-in behind it.
  private static func overlap(_ random: inout SeededGenerator) -> [AccountEvent] {
    let moment: AccountEvent.Hold.Moment = Bool.random(using: &random) ? .beforeArrival : .beforeReply
    let isReading = Int.random(in: 0..<3, using: &random) == 0
    var events: [AccountEvent] = isReading ? [] : [.listen]
    if Int.random(in: 0..<3, using: &random) == 0 {
      let route: SimulatedAccountRoute = isReading ? .profile : .progressWrite
      let hold = AccountEvent.Hold(route: route, moment: moment)
      events.append(isReading ? .read(hold: hold) : .send(hold: hold))
      if Bool.random(using: &random) { events.append(.expireAccess) }
    } else {
      let hold = AccountEvent.Hold(route: .refresh, moment: moment)
      events += [.expireAccess, isReading ? .read(hold: hold) : .send(hold: hold)]
      // Another request that is refused meanwhile, and shares the renewal.
      if Int.random(in: 0..<3, using: &random) == 0 { events.append(isReading ? .send(hold: nil) : .read(hold: nil)) }
    }
    if Int.random(in: 0..<3, using: &random) == 0 { events.append(.endLogins) }
    if Int.random(in: 0..<5, using: &random) > 0 { events += replacement(&random) }
    if Int.random(in: 0..<4, using: &random) == 0 { events.append(.listen) }
    if Int.random(in: 0..<3, using: &random) > 0 { events.append(.answer(0)) }
    return events
  }

  /// The sign-in is recovered or replaced, or the app starts again.
  private static func replacement(_ random: inout SeededGenerator) -> [AccountEvent] {
    switch Int.random(in: 0..<20, using: &random) {
    case 0..<6: return [.signInAgain(asOther: false)]
    case 6..<8: return [.signInAgain(asOther: true)]
    case 8..<12: return [.kill, .launch]
    case 12..<17: return [.signOut(hold: nil, cutAfter: nil), .signIn(user(&random))]
    case 17..<19:
      let step = AccountRemovalCoordinator.Step.allCases.randomElement(using: &random)!
      return [.signOut(hold: nil, cutAfter: step), .launch, .signIn(user(&random))]
    default:
      let moment: AccountEvent.Hold.Moment = Bool.random(using: &random) ? .beforeArrival : .beforeReply
      return [.signOut(hold: .init(route: .logout, moment: moment), cutAfter: nil)]
        + (Bool.random(using: &random) ? [.kill, .launch] : [.answer(0)]) + [.signIn(user(&random))]
    }
  }
}
