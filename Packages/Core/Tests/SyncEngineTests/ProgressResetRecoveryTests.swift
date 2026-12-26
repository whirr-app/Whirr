import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// An interrupted reset resumes against the server row it saw before its first DELETE, and holds
/// for the user rather than delete or overwrite progress it did not see.
@Suite("progressReset interrupted recovery")
struct ProgressResetRecoveryTests {
  static let firstPass = Date(timeIntervalSince1970: 1_700_000_000)

  private static func row(_ body: String) -> HTTPResponse {
    HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
  }

  private static func heldOperation(_ harness: ProgressResetHarness) async throws -> OutboxOperationRecord? {
    try await harness.database.readAsync { db in try OutboxOperationRecord.fetchOne(db) }
  }

  @Test("a retry that finds another device's newer row holds it, never deleting it or restoring")
  func aRetryFindingANewerRowHolds() async throws {
    let http = FakeHTTPClient()
    let harness = try await makeProgressResetHarness(http: http)
    try await harness.intents.resetProgressAsync(
      itemID: ProgressResetHarness.serverItemID, originKey: "fixture-client")
    failNextRequest(http, matching: .delete)
    http.enqueue(
      contentsOf: [
        Self.row(#"{"id":"row-x","ebookProgress":0.2,"lastUpdate":1700000000000}"#),
        Self.row(#"{"id":"row-y","ebookProgress":0.7,"lastUpdate":1700000050000}"#),
      ])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })
    await harness.drainer.drainOutbox(
      now: Self.firstPass.addingTimeInterval(BackoffPolicy.baseDelay), randomUnit: { 1 })

    #expect(http.requests.map(\.method) == [.get, .delete, .get])
    #expect(try await Self.heldOperation(harness)?.state == .needsResolution)
  }

  @Test("a retry that finds the same row changed since it was seen holds it")
  func aRetryFindingTheSameRowChangedHolds() async throws {
    let http = FakeHTTPClient()
    let harness = try await makeProgressResetHarness(http: http)
    try await harness.intents.resetProgressAsync(
      itemID: ProgressResetHarness.serverItemID, originKey: "fixture-client")
    failNextRequest(http, matching: .delete)
    http.enqueue(
      contentsOf: [
        Self.row(#"{"id":"row-x","lastUpdate":1700000000000}"#),
        Self.row(#"{"id":"row-x","lastUpdate":1700000090000}"#),
      ])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })
    await harness.drainer.drainOutbox(
      now: Self.firstPass.addingTimeInterval(BackoffPolicy.baseDelay), randomUnit: { 1 })

    #expect(http.requests.filter { $0.method == .delete }.count == 1)
    #expect(try await Self.heldOperation(harness)?.state == .needsResolution)
  }

  @Test("a retry that finds no row and has a place to put back holds rather than guess")
  func aRetryFindingNoRowWithARestoreHolds() async throws {
    let http = FakeHTTPClient()
    let harness = try await makeProgressResetHarness(http: http)
    try await harness.intents.resetProgressAsync(
      itemID: ProgressResetHarness.serverItemID, originKey: "fixture-client")
    failNextRequest(http, matching: .delete)
    http.enqueue(
      contentsOf: [
        Self.row(#"{"id":"row-x","ebookProgress":0.4}"#),
        HTTPResponse(statusCode: 404, headers: [:], body: Data()),
      ])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })
    await harness.drainer.drainOutbox(
      now: Self.firstPass.addingTimeInterval(BackoffPolicy.baseDelay), randomUnit: { 1 })

    #expect(!http.requests.contains { $0.method == .patch })
    #expect(try await Self.heldOperation(harness)?.state == .needsResolution)
  }

  @Test("a resumed restore that finds its own write already applied only gives it the reset's time")
  func aResumedRestoreFindingItsWriteCompletes() async throws {
    let http = FakeHTTPClient()
    let harness = try await makeProgressResetHarness(http: http)
    try await harness.intents.resetEbookProgressAsync(
      itemID: ProgressResetHarness.serverItemID, originKey: "fixture-client")
    failNextRequest(http, matching: .patch)
    http.enqueue(
      contentsOf: [
        Self.row(#"{"id":"row-1","currentTime":1234,"progress":0.5}"#),
        HTTPResponse(statusCode: 200, headers: [:], body: Data()),  // DELETE
        HTTPResponse(statusCode: 404, headers: [:], body: Data()),  // confirming GET
        Self.row(#"{"id":"row-2","currentTime":1234}"#),  // resumed GET: the PATCH landed
        HTTPResponse(statusCode: 200, headers: [:], body: Data()),
      ])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })
    await harness.drainer.drainOutbox(
      now: Self.firstPass.addingTimeInterval(BackoffPolicy.baseDelay), randomUnit: { 1 })

    #expect(http.requests.map(\.method) == [.get, .delete, .get, .patch, .get, .patch])
    let bodies = try http.requests.filter { $0.method == .patch }.map { request in
      try #require(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
    }
    #expect(bodies.map { $0["currentTime"] as? Double } == [1234, 1234])
    #expect(bodies.map { $0["lastUpdate"] != nil } == [false, true])
    #expect(try harness.queuedOperations().isEmpty)
  }

  @Test("a resumed restore that finds a different position holds it")
  func aResumedRestoreFindingAnotherPositionHolds() async throws {
    let http = FakeHTTPClient()
    let harness = try await makeProgressResetHarness(http: http)
    try await harness.intents.resetEbookProgressAsync(
      itemID: ProgressResetHarness.serverItemID, originKey: "fixture-client")
    failNextRequest(http, matching: .patch)
    http.enqueue(
      contentsOf: [
        Self.row(#"{"id":"row-1","currentTime":1234,"progress":0.5}"#),
        HTTPResponse(statusCode: 200, headers: [:], body: Data()),
        HTTPResponse(statusCode: 404, headers: [:], body: Data()),
        Self.row(#"{"id":"row-2","currentTime":4000}"#),
      ])

    await harness.drainer.drainOutbox(now: Self.firstPass, randomUnit: { 1 })
    await harness.drainer.drainOutbox(
      now: Self.firstPass.addingTimeInterval(BackoffPolicy.baseDelay), randomUnit: { 1 })

    #expect(http.requests.filter { $0.method == .patch }.count == 1)
    #expect(try await Self.heldOperation(harness)?.state == .needsResolution)
  }
}
