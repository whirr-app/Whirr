import Foundation
import Persistence
import TestSupport

@testable import ABSApi
@testable import SyncEngine

/// What one run produced. Two runs of a scenario must be equal, traces included.
struct AccountSimulationResult: Sendable, Equatable {
  /// The rules broken at the first step that broke any.
  var broken: [String] = []
  /// How often each thing worth reaching was reached, to show the histories are not all idle.
  var counts: [String: Int] = [:]
  var trace: [String] = []

  var report: String { (["\(broken.isEmpty ? ["passed"] : broken)"] + trace).joined(separator: "\n") }
}

/// Plays a history against the real client, lifecycle, removal and outbox, and checks the rules after
/// every step. One clock moves only here, and each step is waited out before the next.
final class AccountSimulation {
  private enum Stage { case signedOut, signedIn, signingOut, closed }

  private let phone: SimulatedAccountPhone
  private var stage = Stage.signedOut
  private var result = AccountSimulationResult()
  private var expected = SimulatedAccountRules.Expected()
  private var listenings = 0
  /// The sign-out that has yet to finish.
  private var signingOut: SimulatedAccountOperation?
  /// The server's login each place was heard under.
  private var heardUnder: [Double: Int] = [:]

  private init(scope: OnDiskDatabaseScope) throws { phone = try SimulatedAccountPhone(scope: scope) }

  static func run(_ scenario: AccountScenario) async throws -> AccountSimulationResult {
    try await withOnDiskDatabases(named: "account-simulation") { scope in
      let simulation = try AccountSimulation(scope: scope)
      try await simulation.phone.followFeed()
      do {
        for event in scenario.events {
          try await simulation.play(event)
          guard simulation.result.broken.isEmpty else { break }
        }
        if simulation.result.broken.isEmpty { try await simulation.settle() }
      } catch {
        // Reported as a broken rule is, so a hunt names the history and goes on.
        simulation.result.broken.append("Error \(type(of: error)): \("\(error)".prefix(200))")
      }
      simulation.countDeliveries()
      if simulation.result.broken.isEmpty == false {
        simulation.result.trace += simulation.phone.server.arrivals.map { "  \($0.summary)" }
      }
      try await simulation.phone.kill()
      return simulation.result
    }
  }

  // MARK: - Steps

  private func play(_ event: AccountEvent) async throws {
    let isDone = try await perform(event)
    let name = "\(event)".prefix { $0 != "(" }
    count(isDone ? "\(name)" : "blocked \(name)")
    result.trace.append("\(event)\(isDone ? "" : " (blocked)")")
    try await check()
  }

  /// Returns false when the app would not offer this now.
  private func perform(_ event: AccountEvent) async throws -> Bool {
    switch event {
    case .signIn(let user):
      guard stage == .signedOut else { return false }
      try await phone.signIn(user)
      expected.place = nil
      stage = .signedIn
    case .signOut(let hold, let step): return try await signOut(hold: hold, cutAfter: step)
    case .kill:
      guard stage != .closed else { return false }
      try await kill()
    case .launch: return try await launch()
    case .answer(let index): return try await answer(index)
    case .wait(let minutes): phone.clock.advance(by: Double(minutes) * 60)
    case .expireAccess:
      guard canExpire else { return false }
      phone.server.expireAccessTokens()
    case .endLogins: phone.server.endLogins()
    case .renewalDown(let isDown): phone.server.setRefreshDown(isDown)
    case .listen, .send, .read, .signInAgain:
      guard stage == .signedIn, let app = phone.app else { return false }
      return try await use(app, event)
    }
    return true
  }

  /// A token lasts far longer than any request, so none runs out before a request that was already on
  /// its way when the token was given out has ended.
  private var canExpire: Bool {
    everyApp.allSatisfy { app in
      app.operations.allSatisfy { $0.isHoldingARenewal == false && $0.signIn == app.link.signIn }
    }
  }

  private func use(_ app: SimulatedAccountApp, _ event: AccountEvent) async throws -> Bool {
    // The client sends four requests at a time, and a sign-out needs one of them.
    let hasRoom = app.operations.count < 3
    switch event {
    case .listen:
      listenings += 1
      try app.listen(listenings)
      let place = app.user.place(listenings)
      expected.place = place
      heardUnder[place] = phone.tokens.load(for: app.account).flatMap(phone.server.login(of:))
    case .send(let hold):
      guard app.isSending == false, hasRoom else { return false }
      await app.send(hold: hold)
    case .read(let hold):
      guard hasRoom else { return false }
      await app.readProfile(hold: hold)
    case .signInAgain(asOther: false): try await app.signInAgain()
    case .signInAgain(asOther: true):
      expected.wrongUserAttempts += 1
      do {
        try await app.signInAgain(as: app.user == .alice ? .bob : .alice)
        result.broken.append("AC2: \(app.user)'s account took the other person's sign-in")
      } catch AccountLifecycleError.accountMismatch {}
    default: return false
    }
    return true
  }

  private func signOut(
    hold: AccountEvent.Hold?, cutAfter step: AccountRemovalCoordinator.Step?
  ) async throws -> Bool {
    guard stage == .signedIn, let app = phone.app else { return false }
    await app.removal.setCrashAfterStepForTesting(step)
    let operation = await app.signOut(hold: hold)
    stage = .signingOut
    signingOut = operation
    if step != nil {
      guard app.signOutError.value is AccountRemovalCoordinator.SimulatedCrashForTesting else {
        result.broken.append("AC4: the sign-out did not reach the step it was to stop at")
        return true
      }
      count("cut after \(step!)")
      try await kill()
    } else if operation.isFinished {
      finishSignOut(of: app)
    }
    return true
  }

  private func finishSignOut(of app: SimulatedAccountApp) {
    if app.signOutError.value != nil { result.broken.append("AC4: the sign-out failed") }
    phone.retireApp()
    expected.place = nil
    stage = .signedOut
  }

  private func kill() async throws {
    if stage == .signingOut { count("killed signing out") }
    countApps()
    try await phone.kill()
    stage = .closed
  }

  private func launch() async throws -> Bool {
    guard stage == .closed else { return false }
    let isPending = try await phone.setup().isRemovalPending()
    if isPending { count("resumed removals") }
    let before = phone.server.arrivals.count
    let app = try await phone.launch()
    if isPending, app != nil { result.broken.append("AC4: a removal cut short left the account") }
    if phone.server.arrivals.dropFirst(before).contains(where: { $0.route != .logout }) {
      result.broken.append("AC4: a resumed removal sent something else")
    }
    if app == nil { expected.place = nil }
    stage = app == nil ? .signedOut : .signedIn
    return true
  }

  private var everyApp: [SimulatedAccountApp] { phone.retired + [phone.app].compactMap(\.self) }

  private func answer(_ index: Int) async throws -> Bool {
    let held = everyApp.flatMap { app in app.operations.filter(\.isHeld).map { (app, $0) } }
    guard held.isEmpty == false else { return false }
    let (app, operation) = held[index % held.count]
    if app !== phone.app {
      count("answered after a sign-out")
    } else if operation.signIn != app.link.signIn {
      count("answered after a new sign-in")
    }
    await app.release(operation)
    if stage == .signingOut, app === phone.app, signingOut?.isFinished == true { finishSignOut(of: app) }
    return true
  }

  // MARK: - Rules

  private func check() async throws {
    // In the middle of a removal, part of the account is rightly gone.
    guard result.broken.isEmpty, stage != .closed, stage != .signingOut else { return }
    result.broken = try await SimulatedAccountRules.broken(on: phone, expecting: expected)
  }

  /// The server works again, everything on its way arrives, and whoever is asked to signs in.
  private func settle() async throws {
    phone.server.setRefreshDown(false)
    if stage == .closed { _ = try await launch() }
    while try await answer(0) {
      try await check()
      guard result.broken.isEmpty else { return }
    }
    if let app = phone.app { try await finishSending(app) }
    guard result.broken.isEmpty else { return }
    let (broken, olderArrivedLast) = try await SimulatedAccountRules.brokenAtRest(on: phone, expecting: expected)
    result.broken = broken
    if olderArrivedLast { count("an older place arrived last") }
    if try await phone.followedFeeds() != 1 { result.broken.append("AC4: a followed feed went with an account") }
  }

  private func finishSending(_ app: SimulatedAccountApp) async throws {
    phone.clock.advance(by: 3_600)
    await app.send()
    if try app.waitingEdits() > 0 {
      guard await app.client.isReauthenticationRequired(for: app.account) else {
        result.broken.append("AC2: \(app.user)'s listening waits and nobody was asked to sign in")
        return
      }
      try await check()
      guard result.broken.isEmpty else { return }
      try await app.signInAgain()
      phone.clock.advance(by: 3_600)
      await app.send()
    }
    result.trace.append("settled")
  }

  // MARK: - Counts

  private func count(_ what: String, _ times: Int = 1) {
    if times > 0 { result.counts[what, default: 0] += times }
  }

  /// What each running app has seen, which is forgotten when it is killed.
  private func countApps() {
    count("shared renewals", everyApp.map(\.link.joins).reduce(0, +))
    count("profiles read", everyApp.map(\.profiles.value.count).reduce(0, +))
    count("asked to sign in", everyApp.map(\.authEvents.signInRequests).reduce(0, +))
  }

  private func countDeliveries() {
    let arrivals = phone.server.arrivals
    let taken = arrivals.filter { $0.status == 200 && $0.place != nil }
    count("places taken", taken.count)
    count("replies lost", arrivals.count { $0.isReplyLost })
    count("renewals", arrivals.count { $0.route == .refresh })
    count("old places taken", taken.count { $0.isOld })
    countApps()
    count("sent after recovery", taken.count { arrival in arrival.place.flatMap { heardUnder[$0] } != arrival.login })
  }
}
