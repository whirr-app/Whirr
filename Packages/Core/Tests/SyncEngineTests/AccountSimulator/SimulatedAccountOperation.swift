import ABSApi
import Foundation
import TestSupport
import Testing

/// Something the app has started and the history need not wait for: a drain, a read or a sign-out.
///
/// It may name one of its own requests to be stopped on the way. A hold belongs to the operation that
/// asked for it, so it can never catch a request of anybody else's, and goes when the operation ends.
final class SimulatedAccountOperation: Sendable {
  struct Hold: Sendable, Equatable {
    enum Moment: Sendable {
      /// The server has yet to see the request.
      case beforeArrival
      /// The server has acted, and the answer is on its way back.
      case beforeReply
    }

    let route: SimulatedAccountRoute
    let moment: Moment
  }

  private enum Phase: Sendable { case running, held, joined, finished }

  private struct State {
    var phase = Phase.running
    var hold: Hold?
    /// What stopped it last.
    var held: Hold?
    /// Whose refresh it is waiting for.
    var joined: SimulatedAccountOperation?
    var isReleased = false
  }

  /// The operation a request belongs to. The client's shared refresh runs in a task of its own, which
  /// takes this from whoever started it.
  @TaskLocal static var current: SimulatedAccountOperation?

  let signIn: Int
  private let state: WaitableState<State>

  /// - Parameter signIn: which of its process's sign-ins it began under.
  init(hold: Hold?, signIn: Int) {
    self.signIn = signIn
    state = WaitableState(State(hold: hold), label: "account operation") { "\($0.phase)" }
  }

  var isFinished: Bool { state.value.phase == .finished }
  var isHeld: Bool { state.value.phase == .held }
  var isJoined: Bool { state.value.phase == .joined }
  /// Whether the server has answered its refresh, and the app has yet to hear.
  var isHoldingARenewal: Bool { isHeld && state.value.held == Hold(route: .refresh, moment: .beforeReply) }

  func start(_ work: @escaping @Sendable () async -> Void) {
    Task {
      await Self.$current.withValue(self) { await work() }
      state.mutate { $0.phase = .finished }
    }
  }

  /// Until it has ended, or waits for something only the history can move.
  func waitUntilSettled() async { await state.waitUntil("settles") { $0.phase != .running } }

  func waitUntilFinished() async { await state.waitUntil("finishes") { $0.phase == .finished } }

  /// Lets a held request go on. Cancelling its sender does not, as a request on the network runs on.
  func release() {
    state.mutate {
      $0.isReleased = true
      if $0.phase == .held { $0.phase = .running }
    }
  }

  /// After the refresh that `other` was sending has its answer.
  func resume(joinedTo other: SimulatedAccountOperation) {
    state.mutate { if $0.phase == .joined, $0.joined === other { $0.phase = .running } }
  }

  fileprivate func stop(_ route: SimulatedAccountRoute, _ moment: Hold.Moment) async {
    let isHeld = state.mutate { state in
      guard state.hold == Hold(route: route, moment: moment) else { return false }
      state.held = state.hold
      state.hold = nil
      state.phase = .held
      return true
    }
    guard isHeld else { return }
    // Not cancellable, so the wait runs in a task the sender's cancellation does not reach.
    let state = state
    await Task { _ = await state.waitUntil("is released", timeout: 60) { $0.isReleased } }.value
  }

  fileprivate func join(_ other: SimulatedAccountOperation) {
    state.mutate {
      guard $0.phase == .running else { return }
      $0.phase = .joined
      $0.joined = other
    }
  }
}

/// One process's connection. A dead process sends nothing and hears nothing.
final class SimulatedAccountLink: HTTPClienting, Sendable {
  private struct State {
    var isCut = false
    var isRetired = false
    /// Counts the sign-ins this process has had. A refresh is shared only within one.
    var signIn = 0
    var heldRefresh: (operation: SimulatedAccountOperation, signIn: Int)?
    var joins = 0
  }

  private let server: SimulatedAccountServer
  private let sender: SimulatedUser?
  private let state = Locked(State())

  init(server: SimulatedAccountServer, sender: SimulatedUser?) {
    self.server = server
    self.sender = sender
  }

  /// How many refused requests found a refresh already on its way.
  var joins: Int { state.value.joins }
  var signIn: Int { state.value.signIn }

  /// The account behind it has signed out.
  func retire() { state.withValue { $0.isRetired = true } }
  func cut() { state.withValue { $0.isCut = true } }
  func startNewSignIn() { state.withValue { $0.signIn += 1 } }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    let route = SimulatedAccountRoute(request)
    let operation = SimulatedAccountOperation.current
    let signIn = state.value.signIn
    if route == .refresh, let operation { state.withValue { $0.heldRefresh = (operation, signIn) } }
    await operation?.stop(route, .beforeArrival)
    try checkAlive()
    let isOld = state.withValue { $0.isRetired || operation.map(\.signIn) ?? $0.signIn != $0.signIn }
    let (response, arrival) = await server.respond(to: request, route: route, sender: sender, isOld: isOld)
    await operation?.stop(route, .beforeReply)
    do { try checkAlive() } catch {
      server.replyWasLost(arrival)
      throw error
    }
    if route == .refresh { server.renewalWasHeard(response) }
    if response.statusCode == 401, route != .refresh, let operation { noteJoin(operation, signIn: signIn) }
    return response
  }

  /// The client shares one refresh, so a refused request waits for one that is held.
  private func noteJoin(_ operation: SimulatedAccountOperation, signIn: Int) {
    let refreshing = state.withValue { state -> SimulatedAccountOperation? in
      guard let refresh = state.heldRefresh, refresh.signIn == signIn, state.signIn == signIn,
        refresh.operation !== operation, refresh.operation.isHeld
      else { return nil }
      state.joins += 1
      return refresh.operation
    }
    if let refreshing { operation.join(refreshing) }
  }

  func checkAlive() throws {
    if state.value.isCut { throw URLError(.networkConnectionLost) }
  }
}
