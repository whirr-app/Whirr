import TestSupport
import Testing

@testable import SyncEngine

/// Signing out, signing in and recovering, with the answer to an old request still on its way.md`.
@Suite("Account lifecycle simulator")
struct AccountLifecycleSimulatorTests {

  // MARK: - A late answer after the account was replaced

  /// Alice's request is on its way while the sign-in behind it is replaced.
  struct Replacement: Sendable, CustomTestStringConvertible {
    enum Successor: String, Sendable, CaseIterable {
      case bobSignsIn, aliceSignsBackIn, aliceSignsInAgainInPlace
    }

    enum LateAnswer: String, Sendable, CaseIterable { case renewed, renewalRefused, requestRefused }

    static let all = Successor.allCases.flatMap { successor in
      LateAnswer.allCases.map { Replacement(successor: successor, answer: $0) }
    }

    let successor: Successor
    let answer: LateAnswer
    var testDescription: String { "\(successor.rawValue), \(answer.rawValue)" }

    var scenario: AccountScenario {
      let request: [AccountEvent] =
        switch answer {
        case .renewed: [.expireAccess, .send(hold: .init(route: .refresh, moment: .beforeReply))]
        case .renewalRefused: [.expireAccess, .send(hold: .init(route: .refresh, moment: .beforeArrival))]
        case .requestRefused: [.send(hold: .init(route: .progressWrite, moment: .beforeArrival)), .expireAccess]
        }
      let replacement: [AccountEvent] =
        switch successor {
        case .bobSignsIn: [.signOut(hold: nil, cutAfter: nil), .signIn(.bob), .listen]
        case .aliceSignsBackIn: [.signOut(hold: nil, cutAfter: nil), .signIn(.alice), .listen]
        case .aliceSignsInAgainInPlace: [.signInAgain(asOther: false)]
        }
      // Whatever becomes of the login before, its tokens are refused from here on.
      return AccountScenario(
        events: [.signIn(.alice), .listen] + request + [.endLogins] + replacement + [.answer(0)])
    }
  }

  @Test("an answer to the old sign-in changes nothing for the new one", arguments: Replacement.all)
  func lateAnswerChangesNothing(_ replacement: Replacement) async throws {
    let result = try await AccountSimulation.run(replacement.scenario)
    #expect(result.broken == [], "\(result.report)")
    #expect(result.counts["answer"] == 1, "the answer was late")
    #expect(try await AccountSimulation.run(replacement.scenario) == result)
  }

  // MARK: - Two requests refused together

  @Test("requests refused together share one renewal, and both get their answer")
  func oneRenewalServesBoth() async throws {
    let result = try await AccountSimulation.run(
      AccountScenario(events: [
        .signIn(.alice), .listen, .expireAccess, .send(hold: .init(route: .refresh, moment: .beforeArrival)),
        .read(hold: nil), .answer(0),
      ]))
    #expect(result.broken == [], "\(result.report)")
    #expect(result.counts["renewals"] == 1)
    #expect(result.counts["profiles read"] == 1)
    #expect(result.counts["places taken"] == 1)
  }

  // MARK: - The other person's name

  @Test("signing back in with the other person's name leaves the account and its listening alone")
  func theOtherPersonsNameIsRefused() async throws {
    let result = try await AccountSimulation.run(
      AccountScenario(events: [
        .signIn(.alice), .listen, .expireAccess, .endLogins, .send(hold: nil), .signInAgain(asOther: true),
      ]))
    #expect(result.broken == [], "\(result.report)")
    #expect(result.counts["sent after recovery"] == 1)
  }

  // MARK: - An outage that passes

  @Test("a server that cannot renew a sign-in for a while costs nothing", arguments: [false, true])
  func outagePasses(relaunches: Bool) async throws {
    let outage: [AccountEvent] = [
      .signIn(.alice), .listen, .expireAccess, .renewalDown(true), .send(hold: nil),
    ]
    let result = try await AccountSimulation.run(
      AccountScenario(events: outage + (relaunches ? [.kill, .launch] : []) + [.renewalDown(false)]))
    #expect(result.broken == [], "\(result.report)")
    #expect(result.counts["places taken"] == 1)
  }

  // MARK: - A removal cut short

  @Test(
    "a sign-out cut short finishes at the next launch, before anyone can sign in",
    arguments: AccountRemovalCoordinator.Step.allCases)
  func removalCutShort(after step: AccountRemovalCoordinator.Step) async throws {
    let result = try await AccountSimulation.run(
      AccountScenario(events: [
        .signIn(.alice), .listen, .signOut(hold: nil, cutAfter: step), .launch, .signIn(.bob), .listen,
      ]))
    #expect(result.broken == [], "\(result.report)")
    #expect(result.counts["resumed removals"] == (step == .journalCleared ? nil : 1))
  }

  // MARK: - Random histories

  @Test func aSeedRunsTheSameWayTwice() async throws {
    for seed in SimulatorEffort.seeds(1...20, everyday: 5) {
      let scenario = AccountScenario(seed: seed)
      let result = try await AccountSimulation.run(scenario)
      #expect(result.broken == [], "\(result.report)\n\(scenario.source)")
      #expect(try await AccountSimulation.run(scenario) == result)
    }
  }

  /// Not part of an ordinary run: `AccountSeedHunt` says how to ask for it.
  @Test(.enabled(if: AccountSeedHunt.isRequested), .timeLimit(.minutes(600)))
  func everySeedKeepsEveryRule() async throws {
    let failures = try await AccountSeedHunt.run()
    #expect(failures.isEmpty, "\(failures.joined(separator: "\n\n"))")
  }
}
