import Foundation

@testable import ABSApi

struct LateProfile: HTTPClienting {
  let gate: AccountRemovalCancellationGate
  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    if request.url.path == "/status" { return makeStatusResponse(serverVersion: "2.36.0") }
    if request.url.path == "/login" {
      await gate.block()
      return makeLoginResponse(userId: "user-1")
    }
    guard request.url.path == "/api/me" else { throw APIError.transport }
    await gate.block()
    return HTTPResponse(statusCode: 200, headers: [:], body: Data(#"{"id":"user-1","librariesAccessible":[]}"#.utf8))
  }
}
