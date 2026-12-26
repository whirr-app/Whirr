import Foundation
import TestSupport
import Testing

@testable import ABSApi

/// Models the server's additive sync, its replacing `local-all` upload, and a closed session that
/// is gone from its open list.
final class SwitchServer: Sendable {
  let gate = TestGate<Void>(label: "outgoing stream", ignoresCancellation: true)
  let listened = Locked(0.0)
  let position = Locked(0.0)
  let closed = Locked(false)
  let failUpload = Locked(false)
  let heldPath: String

  init(holding path: String = "") {
    heldPath = path
    if !path.isEmpty { gate.hold() }
  }

  func send(_ request: HTTPRequest) async throws -> HTTPResponse {
    let path = request.url.path
    if path.hasSuffix("/" + heldPath), !heldPath.isEmpty { await gate.pass() }
    let body = try request.body.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    if path == "/api/session/local-all" {
      if failUpload.value { throw FakeHTTPClientError(message: "upload lost") }
      let row = try #require((body?["sessions"] as? [[String: Any]])?.first)
      #expect(row["id"] as? String == "stream")
      listened.value = try #require(row["timeListening"] as? Double)
      position.value = try #require(row["currentTime"] as? Double)
      return HTTPResponse(
        statusCode: 200, headers: [:],
        body: Data(#"{"results":[{"id":"stream","success":true,"progressSynced":true}]}"#.utf8))
    }
    if path == "/api/session/stream" || path == "/api/sessions/open" {
      return HTTPResponse(statusCode: 404, headers: [:], body: Data())
    }
    if path.hasSuffix("/sync") || path.hasSuffix("/close") {
      #expect(!closed.value)
      listened.withValue { $0 += body?["timeListened"] as? Double ?? 0 }
      if path.hasSuffix("/close") { closed.value = true }
    }
    if let value = body?["currentTime"] as? Double { position.value = value }
    return HTTPResponse(statusCode: 200, headers: [:], body: Data())
  }
}
