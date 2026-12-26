import ABSApi
import Foundation
import TestSupport

/// Two people with accounts on one server. Each has a book of the same ID, places in it that nobody
/// else would reach, and a downloaded file of their own.
enum SimulatedUser: String, Sendable, CaseIterable {
  case alice, bob

  static let itemID = "book-1"

  var userID: String { "user-\(rawValue)" }
  /// Where this person has listened to, each time further on. A place names its owner and the
  /// listening it came from wherever it turns up.
  func place(_ listening: Int) -> Double { (self == .alice ? 10_000 : 50_000) + Double(listening) * 10 }
  func owns(_ place: Double) -> Bool { (place < 50_000) == (self == .alice) }
  var fileContents: Data { Data(repeating: self == .alice ? 0xA : 0xB, count: 10) }
}

/// The server calls a history can stop or a report can name.
enum SimulatedAccountRoute: String, Sendable {
  case login, logout, refresh, profile, progressWrite, other

  init(_ request: HTTPRequest) {
    let path = request.url.path
    self =
      switch path {
      case "/login": .login
      case "/logout": .logout
      case "/auth/refresh": .refresh
      default:
        if path == "/api/me" {
          .profile
        } else {
          request.method == .patch && path.hasPrefix("/api/me/progress/") ? .progressWrite : .other
        }
      }
  }
}

/// The simulated server's logins. It outlives every process, and it alone decides whose request each
/// one is. Behind a login sits that person's own `FakeAudiobookshelfServer`.
///
/// Like a real one (2.35.1 and 2.39.0) it takes the refresh token before last for ten minutes, and
/// answers it with the current pair. Ending a login stops its refresh token at once, and its access
/// token only when that expires.
final class SimulatedAccountServer: Sendable {
  /// One request as the server saw it. Holds no token, header, address or body.
  struct Arrival: Sendable, Equatable {
    let route: SimulatedAccountRoute
    /// Who was signed in to the app that sent it. Nil for the sign-in screen.
    let sender: SimulatedUser?
    /// Whose login its token belongs to.
    let recipient: SimulatedUser?
    /// Which login of the server's that was, from 0.
    let login: Int?
    let status: Int
    /// The place it carried, if it was a write.
    let place: Double?
    /// Whether what sent it began under an earlier sign-in than the app's now, or before a sign-out.
    let isOld: Bool
    var isReplyLost = false

    var summary: String {
      let place = place.map { " \(Int($0))" } ?? ""
      return "\(sender?.rawValue ?? "sign-in screen") \(route.rawValue)\(place): \(status), "
        + "login \(login.map(String.init) ?? "none")\(isReplyLost ? ", reply lost" : "")"
    }
  }

  private struct Login {
    let user: SimulatedUser
    var generation = 1
    /// Access tokens up to this generation have stopped working.
    var expiredGeneration = 0
    var renewedAt = Date.distantPast
    /// The last generation whose answer reached the app.
    var heardGeneration = 1
    var isOpen = true
  }

  private struct State {
    var logins: [Login] = []
    var arrivals: [Arrival] = []
    var isRefreshDown = false
  }

  private static let grace: TimeInterval = 600

  private let state = Locked(State())
  private let now: @Sendable () -> Date
  private let libraries: [SimulatedUser: FakeAudiobookshelfServer]

  init(now: @escaping @Sendable () -> Date) {
    self.now = now
    libraries = Dictionary(
      uniqueKeysWithValues: SimulatedUser.allCases.map { ($0, FakeAudiobookshelfServer(now: now)) })
  }

  var arrivals: [Arrival] { state.value.arrivals }

  func place(of user: SimulatedUser) async -> Double? {
    await libraries[user]?.rows[SimulatedUser.itemID]?.currentTime
  }

  // MARK: - What a history does to it

  /// Access tokens given out so far stop working. The latest refresh tokens still do. An access token
  /// lasts far longer than ten minutes, so by then the refresh tokens before last are refused.
  func expireAccessTokens() {
    state.withValue { state in
      for index in state.logins.indices {
        state.logins[index].expiredGeneration = state.logins[index].generation
        state.logins[index].renewedAt = .distantPast
      }
    }
  }

  /// Ends every login so far, as an administrator might, so their refresh tokens are refused.
  func endLogins() {
    state.withValue { state in
      for index in state.logins.indices { state.logins[index].isOpen = false }
    }
  }

  func setRefreshDown(_ isDown: Bool) { state.withValue { $0.isRefreshDown = isDown } }

  /// Whether the server would still renew `pair`, so nobody holding it needs to sign in.
  func canRenew(_ pair: TokenPair) -> Bool {
    state.withValue { state in
      login(renewedBy: pair.refreshToken ?? "", in: state).map { state.logins[$0].isOpen } ?? false
    }
  }

  /// Whether the app was given a later pair than this one.
  func gaveLaterPair(than pair: TokenPair) -> Bool {
    guard let (login, generation) = Self.parts(of: pair.refreshToken ?? "", kind: "refresh") else { return false }
    return generation < state.value.logins[login].heardGeneration
  }

  /// The login a pair belongs to, whatever has become of it.
  func login(of pair: TokenPair) -> Int? { Self.parts(of: pair.refreshToken ?? "", kind: "refresh")?.login }

  /// The last login this person made.
  func lastLogin(of user: SimulatedUser) -> Int? { state.value.logins.lastIndex { $0.user == user } }

  func replyWasLost(_ arrival: Int) { state.withValue { $0.arrivals[arrival].isReplyLost = true } }

  /// The app has the answer to one of its refreshes.
  func renewalWasHeard(_ response: HTTPResponse) {
    guard let user = Self.object(in: response.body)["user"] as? [String: Any],
      let token = user["refreshToken"] as? String,
      let (login, generation) = Self.parts(of: token, kind: "refresh")
    else { return }
    state.withValue { $0.logins[login].heardGeneration = max($0.logins[login].heardGeneration, generation) }
  }

  // MARK: - Requests

  /// Answers, and says which arrival this was.
  func respond(
    to request: HTTPRequest, route: SimulatedAccountRoute, sender: SimulatedUser?, isOld: Bool
  ) async -> (HTTPResponse, Int) {
    let login: Int?
    var response: HTTPResponse
    switch route {
    case .login: (login, response) = logIn(request)
    case .logout: (login, response) = logOut(request)
    case .refresh: (login, response) = refresh(request)
    case .profile, .progressWrite, .other:
      login = authorizedLogin(request)
      response = Self.reply(401)
      if let login { response = await answer(request, route, for: state.value.logins[login].user) }
    }
    let place = route == .progressWrite ? Self.object(in: request.body)["currentTime"] as? Double : nil
    let status = response.statusCode
    let arrival = state.withValue { state in
      state.arrivals.append(
        Arrival(
          route: route, sender: sender, recipient: login.map { state.logins[$0].user }, login: login,
          status: status, place: place, isOld: isOld))
      return state.arrivals.count - 1
    }
    return (response, arrival)
  }

  private func answer(
    _ request: HTTPRequest, _ route: SimulatedAccountRoute, for user: SimulatedUser
  ) async -> HTTPResponse {
    if route == .profile {
      return Self.reply(200, ["id": user.userID, "username": user.rawValue, "librariesAccessible": [String]()])
    }
    return await libraries[user]?.respond(to: request) ?? Self.reply(404)
  }

  private func logIn(_ request: HTTPRequest) -> (Int?, HTTPResponse) {
    guard let name = Self.object(in: request.body)["username"] as? String, let user = SimulatedUser(rawValue: name)
    else { return (nil, Self.reply(401)) }
    return state.withValue { state in
      state.logins.append(Login(user: user))
      return (state.logins.count - 1, Self.tokens(for: state.logins.count - 1, in: state))
    }
  }

  private func logOut(_ request: HTTPRequest) -> (Int?, HTTPResponse) {
    state.withValue { state in
      guard let index = login(renewedBy: request.headers["x-refresh-token"] ?? "", in: state)
      else { return (nil, Self.reply(200)) }
      state.logins[index].isOpen = false
      return (index, Self.reply(200))
    }
  }

  private func refresh(_ request: HTTPRequest) -> (Int?, HTTPResponse) {
    state.withValue { state in
      guard state.isRefreshDown == false else { return (nil, Self.reply(503)) }
      let token = request.headers["x-refresh-token"] ?? ""
      guard let index = login(renewedBy: token, in: state), state.logins[index].isOpen else {
        return (nil, Self.reply(401))
      }
      if Self.parts(of: token, kind: "refresh")?.generation == state.logins[index].generation {
        state.logins[index].generation += 1
        state.logins[index].renewedAt = now()
      }
      return (index, Self.tokens(for: index, in: state))
    }
  }

  private func authorizedLogin(_ request: HTTPRequest) -> Int? {
    let token = String((request.headers["Authorization"] ?? "").dropFirst("Bearer ".count))
    guard let (login, generation) = Self.parts(of: token, kind: "access") else { return nil }
    return generation > state.value.logins[login].expiredGeneration ? login : nil
  }

  // MARK: - Tokens

  private static func token(_ kind: String, for index: Int, in state: State) -> String {
    "\(kind)-\(index)-\(state.logins[index].generation)"
  }

  private static func parts(of token: String, kind: String) -> (login: Int, generation: Int)? {
    let parts = token.split(separator: "-")
    guard parts.count == 3, parts[0] == kind, let login = Int(parts[1]), let generation = Int(parts[2])
    else { return nil }
    return (login, generation)
  }

  /// The login a refresh token still speaks for: the latest token, or the one before it for a while.
  private func login(renewedBy token: String, in state: State) -> Int? {
    guard let (login, generation) = Self.parts(of: token, kind: "refresh") else { return nil }
    let current = state.logins[login]
    let isRecent = now().timeIntervalSince(current.renewedAt) < Self.grace
    return generation == current.generation || (generation == current.generation - 1 && isRecent) ? login : nil
  }

  private static func tokens(for index: Int, in state: State) -> HTTPResponse {
    let user: [String: Any] = [
      "id": state.logins[index].user.userID, "accessToken": token("access", for: index, in: state),
      "refreshToken": token("refresh", for: index, in: state),
    ]
    return reply(200, ["user": user, "userDefaultLibraryId": NSNull()])
  }

  private static func object(in body: Data?) -> [String: Any] {
    (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
  }

  private static func reply(_ status: Int, _ body: [String: Any] = [:]) -> HTTPResponse {
    HTTPResponse(
      statusCode: status, headers: ["Content-Type": "application/json"],
      body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
  }
}
