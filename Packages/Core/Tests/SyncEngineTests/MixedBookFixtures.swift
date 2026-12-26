import Foundation
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

func readMixedBook(
  _ harness: ProgressResetHarness, ago: TimeInterval, progress: Double = 0.4
) async throws {
  _ = try await harness.dao.writeEbookPositionAndEnqueueAsync(
    accountId: harness.accountId, identity: .item(itemId: harness.itemId),
    entityKey: ProgressResetHarness.serverItemID, readingPositionJSON: #"{"href":"Text/chapter.xhtml"}"#,
    ebookProgress: progress, ebookLocation: nil, originKey: "fixture-client",
    now: MixedBookServer.now.addingTimeInterval(-ago))
}

func listenToMixedBook(
  _ harness: ProgressResetHarness, ago: TimeInterval, closing: Bool = true, session name: String = "client-session",
  sequence: Int64 = 10
) async throws {
  let heardAt = MixedBookServer.now.addingTimeInterval(-ago)
  let store = PlaybackSessionStore(database: harness.database, outbox: harness.store)
  let session = try store.startSession(
    accountId: harness.accountId, clientSessionId: name, itemId: harness.itemId,
    startedAt: heardAt.addingTimeInterval(-15), isOffline: true)
  let sessionId = try #require(session.id)
  _ = try store.recordLocalTick(
    sessionId: sessionId,
    tick: PlaybackTick(
      globalPosition: 500, isFinished: false, deltaSecondsSinceLastTick: 15, localSequence: sequence,
      originKey: "fixture-client", segmentKey: "segment", now: heardAt))
  guard closing else { return }
  _ = try store.closeLocalSession(
    sessionId: sessionId,
    tick: PlaybackSessionClose(
      globalPosition: 500, deltaSecondsSinceLastSend: 0, localSequence: sequence + 1, now: heardAt))
}

/// One mixed-format book's row, stamped as 2.35.1 and 2.39.0 do: a PATCH always applies, takes its
/// `lastUpdate` only when the row exists, and is otherwise stamped on arrival. A DELETE removes it. `local-all` is
/// refused by a row that is newer.
struct MixedBookServer: Sendable {
  static let now = Date(timeIntervalSince1970: 1_700_000_000)

  struct Row: Sendable {
    var currentTime: Double
    var ebookProgress: Double
    var lastUpdate: Date
    var id = "row-1"
    var isFinished = false

    static let old = Row(
      currentTime: 100, ebookProgress: 0.1, lastUpdate: Date(timeIntervalSince1970: 1_699_990_000))
  }

  let http: FakeHTTPClient
  let row: Locked<Row?>
  /// Which PATCH, counting from 1, never arrives.
  let failingPatch = Locked(0)
  /// Which PATCH, counting from 1, is applied but never answered.
  let unansweredPatch = Locked(0)

  init(row initial: Row?, now: Date) {
    let row = Locked(initial)
    let patches = Locked(0)
    let failingPatch = failingPatch
    let unansweredPatch = unansweredPatch
    self.row = row
    http = FakeHTTPClient { request in
      let body = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
      if request.url.path == "/api/session/local-all" {
        return Self.upload(body, to: row, now: now)
      }
      if request.method == .delete {
        row.value = nil
        return HTTPResponse(statusCode: 200, headers: [:], body: Data())
      }
      guard request.method == .patch else { return Self.read(row.value) }
      let count = patches.withValue { count -> Int in
        count += 1
        return count
      }
      if count == failingPatch.value { throw FakeHTTPClientError(message: "The PATCH never arrived") }
      row.withValue { row in
        let sent = (body["lastUpdate"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        let stamp = row == nil ? now : sent ?? now
        row = Row(
          currentTime: body["currentTime"] as? Double ?? row?.currentTime ?? 0,
          ebookProgress: body["ebookProgress"] as? Double ?? row?.ebookProgress ?? 0, lastUpdate: stamp,
          id: row?.id ?? "row-new")
      }
      if count == unansweredPatch.value { throw FakeHTTPClientError(message: "The reply was lost") }
      return HTTPResponse(statusCode: 200, headers: [:], body: Data())
    }
  }

  /// Another device uploads listening it did `ago` seconds before now.
  func receiveListeningFromElsewhere(ago: TimeInterval, place: Double) {
    let heardAt = Self.now.addingTimeInterval(-ago).timeIntervalSince1970 * 1000
    let session: [String: Any] = ["id": "elsewhere", "updatedAt": heardAt, "currentTime": place]
    _ = Self.upload(["sessions": [session]], to: row, now: Self.now)
  }

  private static func read(_ row: Row?) -> HTTPResponse {
    guard let row else { return HTTPResponse(statusCode: 404, headers: [:], body: Data()) }
    let body: [String: Any] = [
      "id": row.id, "libraryItemId": ProgressResetHarness.serverItemID, "currentTime": row.currentTime,
      "ebookProgress": row.ebookProgress, "isFinished": row.isFinished,
      "lastUpdate": (row.lastUpdate.timeIntervalSince1970 * 1000).rounded(),
    ]
    return HTTPResponse(statusCode: 200, headers: [:], body: try! JSONSerialization.data(withJSONObject: body))
  }

  private static func upload(_ body: [String: Any], to row: Locked<Row?>, now: Date) -> HTTPResponse {
    let sessions = body["sessions"] as? [[String: Any]] ?? []
    let results = sessions.map { session -> [String: Any] in
      let heardAt = Date(timeIntervalSince1970: (session["updatedAt"] as? Double ?? 0) / 1000)
      let isApplied = row.withValue { row in
        if let current = row, current.lastUpdate > heardAt { return false }
        row = Row(
          currentTime: session["currentTime"] as? Double ?? 0, ebookProgress: row?.ebookProgress ?? 0,
          lastUpdate: row == nil ? now : heardAt, id: row?.id ?? "row-new")
        return true
      }
      return ["id": session["id"] as? String ?? "", "success": true, "progressSynced": isApplied]
    }
    return HTTPResponse(
      statusCode: 200, headers: [:], body: try! JSONSerialization.data(withJSONObject: ["results": results]))
  }
}
