import ABSApi
import Foundation
import TestSupport

/// The server calls a request failure can name.
enum SimulatedRoute: String, Sendable, CaseIterable {
  case play, sync, close, localAll, session, progressRead, progressWrite, progressDelete, me, library, show, other

  init(_ request: HTTPRequest) {
    let path = request.url.path.split(separator: "/").map(String.init)
    self =
      switch (request.method, path.last) {
      case (.post, _) where path.starts(with: ["api", "items"]) && path.dropFirst(3).first == "play": .play
      case (.post, "sync"): .sync
      case (.post, "close"): .close
      case (.post, "local-all"): .localAll
      case (.get, "me"): .me
      case (.get, _) where path.starts(with: ["api", "libraries"]): .library
      case (.get, _) where path.starts(with: ["api", "items"]): .show
      case (.get, _) where path.starts(with: ["api", "session"]): .session
      case (.get, _) where path.starts(with: ["api", "me", "progress"]): .progressRead
      case (.patch, _) where path.starts(with: ["api", "me", "progress"]): .progressWrite
      case (.delete, _) where path.starts(with: ["api", "me", "progress"]): .progressDelete
      default: .other
      }
  }
}

/// How one request fails. SPEC §5: a 500 or 429 never follows an effect, so there is no such case.
enum SimulatedFailure: Sendable, Equatable {
  /// The connection fails before the server sees the request.
  case unreachable
  /// The server answers without acting.
  case refused(Int)
  /// The server acts, and the reply is lost.
  case replyLost
  /// The server acts, and a proxy answers for it.
  case gatewayError(Int)
  /// The process dies while it waits for the answer. Its database closes there and then, so nothing
  /// it does next is saved.
  case killed(arrives: Bool)
}

/// One request as the server or the network saw it.
struct SimulatedRequest: Sendable {
  let device: Int
  let route: SimulatedRoute
  let method: String
  let path: String
  let body: String
  /// Nil when the device got no answer.
  let status: Int?
  let reachedServer: Bool

  /// Whether it carries a position or listening of its own. A body-less close does not.
  var writesProgress: Bool {
    switch route {
    case .sync, .localAll, .progressWrite, .progressDelete: true
    case .close: body.contains("currentTime")
    case .play, .session, .progressRead, .me, .library, .show, .other: false
    }
  }
}

/// A device's connection, which outlives its processes: relaunching the app brings no signal back.
final class SimulatedConnection: Sendable {
  private struct State {
    var isOnline = true
    var failures: [SimulatedRoute: [SimulatedFailure]] = [:]
  }

  private let state = Locked(State())

  var isOnline: Bool {
    get { state.value.isOnline }
    set { state.withValue { $0.isOnline = newValue } }
  }

  /// Online, with no failure waiting.
  var isClear: Bool { state.withValue { $0.isOnline && $0.failures.values.allSatisfy(\.isEmpty) } }

  func fail(_ route: SimulatedRoute, _ failure: SimulatedFailure) {
    state.withValue { $0.failures[route, default: []].append(failure) }
  }

  func clearFailures() {
    state.withValue { $0.failures = [:] }
  }

  /// Nil when offline, else the failure waiting for this route, if any.
  func use(for route: SimulatedRoute) -> (reachable: Bool, failure: SimulatedFailure?) {
    state.withValue { state in
      guard state.isOnline else { return (false, nil) }
      guard state.failures[route]?.isEmpty == false else { return (true, nil) }
      return (true, state.failures[route]?.removeFirst())
    }
  }
}

/// One process's use of its device's network. A failure names the device's next request on a route, never
/// "the next request": the drainer sends different queues at once, so their order is not fixed.
final class SimulatedLink: HTTPClienting, @unchecked Sendable {
  private let device: Int
  private let connection: SimulatedConnection
  private let server: FakeAudiobookshelfServer
  private let world: FakeSyncClock
  private let record: @Sendable (SimulatedRequest) -> Void
  private let die: @Sendable (_ request: String) async -> Void
  private let isCut = Locked(false)

  init(
    device: Int, connection: SimulatedConnection, server: FakeAudiobookshelfServer, world: FakeSyncClock,
    record: @escaping @Sendable (SimulatedRequest) -> Void, die: @escaping @Sendable (_ request: String) async -> Void
  ) {
    self.device = device
    self.connection = connection
    self.server = server
    self.world = world
    self.record = record
    self.die = die
  }

  /// The process died: nothing it still holds can send again.
  func cut() {
    isCut.value = true
  }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    let route = SimulatedRoute(request)
    // Arrival is always later than the write it carries, so the server's stamp never ties with it.
    world.advance(by: 0.003)
    let (reachable, failure) = isCut.value ? (false, nil) : connection.use(for: route)
    guard reachable else {
      note(request, route, status: nil, reachedServer: false)
      throw URLError(.notConnectedToInternet)
    }
    switch failure {
    case .unreachable:
      note(request, route, status: nil, reachedServer: false)
      throw URLError(.cannotConnectToHost)
    case .refused(let status):
      note(request, route, status: status, reachedServer: false)
      return HTTPResponse(statusCode: status, headers: [:], body: Data())
    case .replyLost:
      _ = await server.respond(to: request)
      note(request, route, status: nil, reachedServer: true)
      throw URLError(.networkConnectionLost)
    case .gatewayError(let status):
      _ = await server.respond(to: request)
      note(request, route, status: status, reachedServer: true)
      return HTTPResponse(statusCode: status, headers: [:], body: Data())
    case .killed(let arrives):
      cut()
      if arrives { _ = await server.respond(to: request) }
      note(request, route, status: nil, reachedServer: arrives)
      await die("\(route.rawValue) \(arrives ? "after" : "before")")
      throw URLError(.networkConnectionLost)
    case nil:
      let response = await server.respond(to: request)
      // Another request's kill may have ended the process while this one was away.
      let died = isCut.value
      note(request, route, status: died ? nil : response.statusCode, reachedServer: true)
      if died { throw URLError(.networkConnectionLost) }
      return response
    }
  }

  private func note(_ request: HTTPRequest, _ route: SimulatedRoute, status: Int?, reachedServer: Bool) {
    record(
      SimulatedRequest(
        device: device, route: route, method: request.method.rawValue, path: request.url.path,
        body: request.body.map(Self.stableText) ?? "", status: status,
        reachedServer: reachedServer))
  }

  /// JSON with its keys sorted. The encoder's own order changes from run to run.
  private static func stableText(_ body: Data) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: body),
      let sorted = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    else { return String(decoding: body, as: UTF8.self) }
    return String(decoding: sorted, as: UTF8.self)
  }
}
