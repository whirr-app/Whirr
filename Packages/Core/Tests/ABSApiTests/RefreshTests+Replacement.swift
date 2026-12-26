import Foundation
import Testing

@testable import ABSApi

/// Signing in again while something sent with the old pair is still unanswered. The late answer is
/// about the old pair, so it neither locks the new one out nor replaces it.
extension RefreshTests {
  private var oldTokens: TokenPair { TokenPair(accessToken: "old-access", refreshToken: "old-refresh") }
  private var newTokens: TokenPair { TokenPair(accessToken: "new-access", refreshToken: "new-refresh") }

  private func response(_ status: Int) -> HTTPResponse { HTTPResponse(statusCode: status, headers: [:], body: Data()) }

  @Test("a refresh answered after signing in again changes nothing", arguments: [401, 200])
  func aLateRefreshAnswerLeavesTheNewPair(status: Int) async throws {
    let server = try makeServer()
    let store = InMemoryTokenStore()
    let account = try TokenAccount(server: server, userID: "user_fixture")
    try store.save(oldTokens, for: account)
    let transport = BlockingRefreshHTTPClient()
    await transport.stub(path: "/items", responses: [response(401), response(200), response(200)])
    let client = AuthenticatedHTTPClient(
      transport: transport, requestBuilder: RequestBuilder(server: server), tokenStore: store,
      account: account, initialTokens: oldTokens)
    let request = try makeItemsRequest(server: server)

    let waiting = Task { try await client.send(request) }
    await transport.waitUntilRefreshStarted()
    try store.save(newTokens, for: account)
    await client.replaceTokens(newTokens)
    await transport.releaseRefresh(
      with: status == 200
        ? makeRefreshResponse(accessToken: "late-access", refreshToken: "late-refresh") : response(status))

    // The request that was waiting goes out again under the new pair, and so does the next one.
    #expect(try await waiting.value.statusCode == 200)
    #expect(try await client.send(request).statusCode == 200)
    #expect(await client.isReauthenticationRequired == false)
    #expect(try store.load(for: account) == newTokens)
    #expect(await transport.requestCount(forPath: "/auth/refresh") == 1)
    let sent = await transport.requests.filter { $0.url.path == "/items" }.map { $0.headers["Authorization"] }
    #expect(sent == ["Bearer old-access", "Bearer new-access", "Bearer new-access"])
  }

  /// Signing in saves the new pair before it reaches the client that is waiting.
  @Test("a refresh that succeeds between saving the new pair and using it does not overwrite it")
  func aLateRotationKeepsTheSavedPair() async throws {
    let server = try makeServer()
    let store = InMemoryTokenStore()
    let account = try TokenAccount(server: server, userID: "user_fixture")
    try store.save(oldTokens, for: account)
    let transport = BlockingRefreshHTTPClient()
    await transport.stub(path: "/items", responses: [response(401), response(200)])
    let client = AuthenticatedHTTPClient(
      transport: transport, requestBuilder: RequestBuilder(server: server), tokenStore: store,
      account: account, initialTokens: oldTokens)
    let request = try makeItemsRequest(server: server)

    let waiting = Task { try await client.send(request) }
    await transport.waitUntilRefreshStarted()
    try store.save(newTokens, for: account)
    await transport.releaseRefresh(with: makeRefreshResponse(accessToken: "late-access", refreshToken: "late-refresh"))

    #expect(try await waiting.value.statusCode == 200)
    #expect(try store.load(for: account) == newTokens)
    #expect(await transport.requests.last?.headers["Authorization"] == "Bearer new-access")
  }

  @Test("a refusal of the old access token does not lock the new pair", arguments: ["old-refresh", nil])
  func aLateRefusalOfARequestLeavesTheNewPair(refreshToken: String?) async throws {
    let server = try makeServer()
    let account = try TokenAccount(server: server, userID: "user_fixture")
    let transport = ReplacingHTTPClient(responses: [response(401), response(200)])
    let client = AuthenticatedHTTPClient(
      transport: transport, requestBuilder: RequestBuilder(server: server), tokenStore: InMemoryTokenStore(),
      account: account, initialTokens: TokenPair(accessToken: "old-access", refreshToken: refreshToken))
    let replacement = TokenPair(accessToken: "new-access", refreshToken: refreshToken.map { _ in "new-refresh" })
    await transport.beforeAnswer(1) { await client.replaceTokens(replacement) }

    #expect(try await client.send(makeItemsRequest(server: server)).statusCode == 200)
    #expect(await client.isReauthenticationRequired == false)
    #expect(await transport.sent == ["/items Bearer old-access", "/items Bearer new-access"])
  }

  @Test("a refused retry does not lock a pair that replaced its own meanwhile")
  func aLateRefusalOfARetryLeavesTheNewPair() async throws {
    let server = try makeServer()
    let store = InMemoryTokenStore()
    let account = try TokenAccount(server: server, userID: "user_fixture")
    try store.save(oldTokens, for: account)
    let transport = ReplacingHTTPClient(responses: [
      response(401), makeRefreshResponse(accessToken: "rotated", refreshToken: "rotated-refresh"),
      response(401), response(200),
    ])
    let client = AuthenticatedHTTPClient(
      transport: transport, requestBuilder: RequestBuilder(server: server), tokenStore: store,
      account: account, initialTokens: oldTokens)
    let replacement = newTokens
    await transport.beforeAnswer(3) { await client.replaceTokens(replacement) }

    // One retry is the limit, so this request fails as one worth sending again.
    await #expect(throws: APIError.transport) { try await client.send(makeItemsRequest(server: server)) }
    #expect(await client.isReauthenticationRequired == false)
    #expect(try await client.send(makeItemsRequest(server: server)).statusCode == 200)
    #expect(await transport.sent.last == "/items Bearer new-access")
  }

  @Test("signing out while a request is out sends nothing more")
  func aLateRefusalAfterSignOutIsNotRetried() async throws {
    let server = try makeServer()
    let account = try TokenAccount(server: server, userID: "user_fixture")
    let transport = ReplacingHTTPClient(responses: [response(401)])
    let client = AuthenticatedHTTPClient(
      transport: transport, requestBuilder: RequestBuilder(server: server), tokenStore: InMemoryTokenStore(),
      account: account, initialTokens: oldTokens)
    await transport.beforeAnswer(1) { await client.invalidateForLogout() }

    await #expect(throws: APIError.cancelled) { try await client.send(makeItemsRequest(server: server)) }
    #expect(await transport.sent.count == 1)
  }
}

/// Answers in order, and can do something between receiving a request and answering it.
private actor ReplacingHTTPClient: HTTPClienting {
  private var responses: [HTTPResponse]
  private var actions: [Int: @Sendable () async -> Void] = [:]
  private(set) var sent: [String] = []

  init(responses: [HTTPResponse]) { self.responses = responses }

  func beforeAnswer(_ number: Int, _ action: @escaping @Sendable () async -> Void) { actions[number] = action }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    sent.append("\(request.url.path) \(request.headers["Authorization"] ?? "")")
    let answer = responses.removeFirst()
    await actions[sent.count]?()
    return answer
  }
}
