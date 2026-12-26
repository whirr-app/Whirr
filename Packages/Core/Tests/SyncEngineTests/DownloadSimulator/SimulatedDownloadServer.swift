import ABSApi
import Foundation
import TestSupport

/// The two things downloads ask the server for by themselves: a book's files, and new tokens.
final class SimulatedDownloadServer: Sendable {
  enum Route: String, Sendable, CaseIterable { case itemDetail, refresh }

  private struct State {
    var isUp = true
    var generation = 1
    var hasSession = true
  }

  private let state = Locked(State())

  var isUp: Bool {
    get { state.value.isUp }
    set { state.withValue { $0.isUp = newValue } }
  }
  var hasSession: Bool { state.value.hasSession }

  func expireToken() { state.withValue { $0.generation += 1 } }
  func endSession() {
    state.withValue {
      $0.generation += 1
      $0.hasSession = false
    }
  }

  func signIn() -> TokenPair {
    state.withValue {
      $0.hasSession = true
      $0.generation += 1
      return Self.tokens($0.generation)
    }
  }

  static func tokens(_ generation: Int) -> TokenPair {
    TokenPair(accessToken: "access-\(generation)", refreshToken: "refresh-\(generation)")
  }

  func accepts(token: String) -> Bool { token == Self.tokens(state.value.generation).accessToken }

  func answer(_ request: HTTPRequest) throws -> HTTPResponse {
    guard state.value.isUp else { return Self.response(503, [:]) }
    if request.url.path.hasSuffix("/auth/refresh") {
      guard hasSession else { return Self.response(401, [:]) }
      let tokens = Self.tokens(state.value.generation)
      return Self.response(
        200, ["user": ["accessToken": tokens.accessToken, "refreshToken": tokens.refreshToken ?? ""]])
    }
    let token = (request.headers["Authorization"] ?? "").dropFirst("Bearer ".count)
    guard accepts(token: String(token)) else { return Self.response(401, [:]) }
    guard let book = SimulatedDownload.books.first(where: { request.url.path.hasSuffix("/items/\($0.itemID)") })
    else { throw FakeHTTPClientError(message: "the fake server cannot answer \(request.url.path)") }
    return Self.response(200, Self.detail(of: book))
  }

  private static func detail(of book: SimulatedDownload) -> [String: Any] {
    [
      "id": book.itemID, "libraryId": "library", "mediaType": "book", "libraryFiles": [[String: Any]](),
      "media": [
        "metadata": ["title": book.itemID], "duration": 60.0 * Double(book.files.count),
        "audioFiles": book.files.enumerated().map { index, file -> [String: Any] in
          [
            "index": index + 1, "ino": file.ino, "duration": 60.0, "mimeType": "audio/mpeg",
            "metadata": ["size": file.size],
          ]
        },
        "tracks": [[String: Any]](), "chapters": [[String: Any]](),
      ] as [String: Any],
    ]
  }

  private static func response(_ status: Int, _ body: [String: Any]) -> HTTPResponse {
    HTTPResponse(
      statusCode: status, headers: ["Content-Type": "application/json"],
      body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
  }
}

/// One process's connection to the server.
final class SimulatedDownloadLink: HTTPClienting, Sendable {
  typealias Interruption = @Sendable () async -> Void

  private let server: SimulatedDownloadServer
  private let isOnline: @Sendable () -> Bool
  private let life: SimulatedLife
  private let interruptions = Locked<[SimulatedDownloadServer.Route: Interruption]>([:])
  /// The client then waits a random time before it refreshes again.
  let refreshFailed = Locked(false)

  init(server: SimulatedDownloadServer, life: SimulatedLife, isOnline: @escaping @Sendable () -> Bool) {
    self.server = server
    self.life = life
    self.isOnline = isOnline
  }

  /// Runs `action` while the next request to `route` is on its way.
  func interrupt(_ route: SimulatedDownloadServer.Route, _ action: @escaping Interruption) {
    interruptions.withValue { $0[route] = action }
  }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    let route: SimulatedDownloadServer.Route = request.url.path.hasSuffix("/auth/refresh") ? .refresh : .itemDetail
    var answer: Result<HTTPResponse, any Error> = .failure(URLError(.notConnectedToInternet))
    guard life.isAlive else { return try answer.get() }
    life.cross {
      if isOnline() { answer = Result { try server.answer(request) } }
    }
    if life.isAlive, let action = interruptions.withValue({ $0.removeValue(forKey: route) }) { await action() }
    guard life.isAlive else { throw URLError(.networkConnectionLost) }
    if route == .refresh, (try? answer.get().statusCode).map({ $0 >= 500 }) ?? true { refreshFailed.value = true }
    return try answer.get()
  }
}
