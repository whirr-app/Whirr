import ABSApi
import Foundation
import TestSupport
import Testing

struct ServerConformanceFixture: Decodable {
  enum Name: String, CaseIterable, Sendable {
    case audiobook = "sync-simulator-server-conformance"
    case media = "sync-simulator-media-conformance"
  }

  /// What the scenario plays or reads.
  enum Media: String, Decodable, Sendable { case audiobook, mixed, ebook, episode }

  struct Scenario: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    /// Absent in the audiobook fixture.
    let media: Media?
    let steps: [Step]
    var testDescription: String { name }
  }

  struct Step: Decodable, Sendable {
    let send: Send
    let observed: Observed
  }

  struct Send: Decodable, Sendable {
    let op: String
    /// "second" for the scenario's other book, which the step then reports on too.
    let on: String?
    let session: String?
    let device: String?
    let row: Int?
    /// Seconds from now, sent as `lastUpdate` (PATCH) or `updatedAt` (local-all).
    let stampOffset: Double?
    let body: Body?
    /// The second book's session in the same local-all.
    let secondBody: Body?

    var itemID: String { on == nil ? "book-1" : "book-2" }
  }

  /// Every body field any scenario sends. Absent fields stay absent on the wire.
  struct Body: Codable, Sendable {
    var currentTime: Double?
    var duration: Double?
    var progress: Double?
    var isFinished: Bool?
    var timeListened: Double?
    var timeListening: Double?
    var ebookProgress: Double?
    var ebookLocation: String?
    var lastUpdate: Double?
  }

  struct Observed: Decodable, Sendable, Equatable {
    var status: Int
    var listened: Double
    var row: Row?
    var currentTime: Double?
    var timeListening: Double?
    var success: Bool?
    var progressSynced: Bool?
  }

  struct Row: Decodable, Sendable, Equatable {
    /// 0 for the scenario's first row, 1 for the row that replaced it after a DELETE.
    var number: Int
    var currentTime: Double
    var duration: Double
    var isFinished: Bool
    var hasFinishDate: Bool
    /// Recorded only for a title with an ebook.
    var ebookProgress: Double?
    var ebookLocation: String?
    var lastUpdate: Stamp
    var startedAt: Stamp
  }

  enum Stamp: String, Decodable, Sendable {
    case unchanged, sent, arrival, unexplained
  }

  let duration: Double
  let measuredOn: [String]
  let scenarios: [Scenario]

  static func load(_ name: Name) throws -> Self {
    try JSONDecoder().decode(Self.self, from: Fixtures.data(named: name.rawValue))
  }

  static func allScenarios() throws -> [Scenario] { try Name.allCases.flatMap { try load($0).scenarios } }

  /// Both were measured with files of one length.
  static func duration() throws -> Double {
    let durations = try Set(Name.allCases.map { try load($0).duration })
    return try #require(durations.count == 1 ? durations.first : nil)
  }
}

/// Sends a scenario's steps to a fresh fake server and describes each result the way the probe
/// described the real one. The clock moves before each write, so "unchanged" and "arrival" never match
/// by accident. It stands still for a read, which may be the first look at what the last write did.
final class ServerConformanceReplay {
  let server: FakeAudiobookshelfServer
  private let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
  private let duration: Double
  private let media: ServerConformanceFixture.Media
  private var sessions: [String: String] = [:]
  private var rowIDs: [String] = []
  private var previous: [String: FakeAudiobookshelfServer.ProgressRow] = [:]

  /// The scenario's title is "book-1" whatever it is, inside "show-1" when it is an episode.
  init(duration: Double, scenario: ServerConformanceFixture.Scenario) {
    self.duration = duration
    let media = scenario.media ?? .audiobook
    self.media = media
    let clock = clock
    server = FakeAudiobookshelfServer(
      books: [
        .init(duration: duration, showID: media == .episode ? "show-1" : nil),
        .init(id: "book-2", duration: duration),
      ], now: { clock.value })
  }

  private var episodeSuffix: String { media == .episode ? "/book-1" : "" }

  private func libraryItemID(_ titleID: String) -> String { media == .episode ? "show-1" : titleID }

  func perform(_ send: ServerConformanceFixture.Send) async throws -> ServerConformanceFixture.Observed {
    if send.op != "get" { clock.withValue { $0 += 1 } }
    let now = Self.milliseconds(clock.value)
    let sent = send.stampOffset.map { now + Int64($0 * 1000) }
    var observed = ServerConformanceFixture.Observed(status: 200, listened: 0)
    if send.op == "restart" {
      await server.restart()
    } else {
      let response = await server.respond(to: try request(for: send, sent: sent))
      observed.status = response.statusCode
      try read(response, for: send, into: &observed)
    }
    observed.listened = await server.totalListened
    observed.row = describe(await server.rows[send.itemID], of: send.itemID, now: now, sent: sent)
    return observed
  }

  static func request(_ method: HTTPMethod, _ path: String, body: Data? = nil) -> HTTPRequest {
    HTTPRequest(
      method: method, url: URL(string: "https://simulator.test" + path)!, headers: [:], body: body,
      routeTemplate: path)
  }

  private func request(for send: ServerConformanceFixture.Send, sent: Int64?) throws -> HTTPRequest {
    let itemID = libraryItemID(send.itemID)
    let progressPath = "/api/me/progress/\(itemID)" + episodeSuffix
    switch send.op {
    case "patch":
      var body = try #require(send.body)
      body.lastUpdate = sent.map(Double.init)
      return Self.request(.patch, progressPath, body: try JSONEncoder().encode(body))
    case "delete":
      let row = try #require(send.row)
      return Self.request(.delete, "/api/me/progress/\(rowIDs[row])")
    case "get":
      return Self.request(.get, progressPath)
    case "play":
      let body = ["deviceInfo": ["deviceId": try #require(send.device)]]
      return Self.request(
        .post, "/api/items/\(itemID)/play" + episodeSuffix, body: try JSONEncoder().encode(body))
    case "sync", "close":
      let session = try sessionID(send)
      return Self.request(
        .post, "/api/session/\(session)/\(send.op)", body: try send.body.map { try JSONEncoder().encode($0) })
    case "getSession":
      return Self.request(.get, "/api/session/\(try sessionID(send))")
    case "localAll":
      return Self.request(.post, "/api/session/local-all", body: try localAllBody(send, sent: #require(sent)))
    default:
      throw FakeHTTPClientError(message: "unknown op \(send.op)")
    }
  }

  private func sessionID(_ send: ServerConformanceFixture.Send) throws -> String {
    let name = try #require(send.session)
    return try #require(sessions[name])
  }

  private func localAllBody(_ send: ServerConformanceFixture.Send, sent: Int64) throws -> Data {
    let name = try #require(send.session)
    let id = sessions[name] ?? "offline-\(name)"
    sessions[name] = id
    var batch = [try session(id, itemID: send.itemID, body: send.body, sent: sent)]
    if let second = send.secondBody {
      batch.append(try session("\(id)-second", itemID: "book-2", body: second, sent: sent))
    }
    return try JSONSerialization.data(withJSONObject: ["sessions": batch])
  }

  private func session(
    _ id: String, itemID: String, body: ServerConformanceFixture.Body?, sent: Int64
  ) throws -> [String: Any] {
    var session: [String: Any] = [
      "id": id, "libraryItemId": libraryItemID(itemID), "duration": duration, "startTime": 0,
      "startedAt": sent - 60_000, "updatedAt": sent,
      "currentTime": try #require(body?.currentTime), "timeListening": try #require(body?.timeListening),
    ]
    if media == .episode { session["episodeId"] = itemID }
    return session
  }

  private func read(
    _ response: HTTPResponse, for send: ServerConformanceFixture.Send,
    into observed: inout ServerConformanceFixture.Observed
  ) throws {
    guard response.statusCode == 200, response.body.isEmpty == false else { return }
    let object = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
    switch send.op {
    case "play":
      let name = try #require(send.session)
      sessions[name] = object["id"] as? String
      observed.currentTime = object["currentTime"] as? Double
    case "getSession":
      observed.timeListening = object["timeListening"] as? Double
    case "localAll":
      let result = (object["results"] as? [[String: Any]])?.first
      observed.success = result?["success"] as? Bool
      observed.progressSynced = result?["progressSynced"] as? Bool
    default:
      break
    }
  }

  private func describe(
    _ row: FakeAudiobookshelfServer.ProgressRow?, of itemID: String, now: Int64, sent: Int64?
  ) -> ServerConformanceFixture.Row? {
    defer { previous[itemID] = row }
    guard let row else { return nil }
    if rowIDs.contains(row.id) == false { rowIDs.append(row.id) }
    let before = previous[itemID].flatMap { $0.id == row.id ? $0 : nil }
    func stamp(_ value: Int64, was: Int64?) -> ServerConformanceFixture.Stamp {
      if value == was { return .unchanged }
      if value == sent { return .sent }
      return value == now ? .arrival : .unexplained
    }
    let hasEbook = media == .mixed || media == .ebook
    return ServerConformanceFixture.Row(
      number: rowIDs.firstIndex(of: row.id) ?? -1, currentTime: row.currentTime, duration: row.duration,
      isFinished: row.isFinished, hasFinishDate: row.finishedAt != nil,
      ebookProgress: hasEbook ? row.ebookProgress : nil, ebookLocation: hasEbook ? row.ebookLocation : nil,
      lastUpdate: stamp(row.updatedAt, was: before?.updatedAt),
      startedAt: stamp(row.startedAt, was: before?.startedAt))
  }

  private static func milliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded())
  }
}
