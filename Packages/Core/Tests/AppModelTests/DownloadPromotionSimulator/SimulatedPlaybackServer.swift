import Foundation
import TestSupport

@testable import ABSApi

/// Plays back what the server would hold: a place for each book, and the seconds each session sent.
final class SimulatedPlaybackServer: Sendable {
  private struct State {
    var isUp = true
    var answered: [String] = []
    var sessions: [String: String] = [:]
    var listened: [String: Double] = [:]
    var localListened: [String: (itemID: String, seconds: Double)] = [:]
    var places: [String: Double] = [:]
  }

  private let state = Locked(State())

  var isUp: Bool {
    get { state.value.isUp }
    set { state.withValue { $0.isUp = newValue } }
  }

  func secondsListened(to itemID: String) -> Double {
    let state = state.value
    let streamed = state.listened.filter { state.sessions[$0.key] == itemID }.values.reduce(0, +)
    return streamed + state.localListened.values.filter { $0.itemID == itemID }.map(\.seconds).reduce(0, +)
  }

  /// Every request and its status, for a failure's report.
  var answered: [String] { state.value.answered }

  func note(_ line: String) { state.withValue { $0.answered.append(line) } }

  func answer(_ request: HTTPRequest) throws -> HTTPResponse {
    guard isUp else { throw URLError(.notConnectedToInternet) }
    let response = respond(to: request)
    let sent = request.body.map { String(decoding: $0.prefix(400), as: UTF8.self) } ?? ""
    state.withValue {
      $0.answered.append("\(request.method.rawValue) \(request.url.path) \(response.statusCode) \(sent)")
    }
    return response
  }

  private func respond(to request: HTTPRequest) -> HTTPResponse {
    let parts = request.url.path.split(separator: "/").map(String.init)
    let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    switch (parts.dropFirst().first, parts.last) {
    case ("items", "play"): return play(itemID: parts[2])
    case ("items", _): return Self.response(200, Self.detail(itemID: parts[2]))
    case ("session", "local-all"): return receiveLocal(body)
    case ("session", "sync"), ("session", "close"):
      receive(body, for: parts[2])
      return Self.response(200, [:])
    default: return Self.response(404, [:])
    }
  }

  private func play(itemID: String) -> HTTPResponse {
    let (id, place) = state.withValue { state -> (String, Double) in
      let id = "server-session-\(state.sessions.count + 1)"
      state.sessions[id] = itemID
      return (id, state.places[itemID] ?? 0)
    }
    let tracks = Self.tracks.map { track -> [String: Any] in
      [
        "index": track.index, "startOffset": track.start, "duration": track.duration, "title": "Part",
        "contentUrl": "/api/items/\(itemID)/file/10\(track.index)", "mimeType": "audio/mp4",
      ]
    }
    return Self.response(
      200,
      [
        "id": id, "libraryItemId": itemID, "mediaType": "book", "displayTitle": itemID,
        "duration": SimulatedBook.duration, "currentTime": place, "playMethod": 0,
        "deviceInfo": ["deviceId": "device"], "audioTracks": tracks, "chapters": [[String: Any]](),
      ])
  }

  private func receive(_ body: [String: Any], for session: String) {
    state.withValue { state in
      state.listened[session, default: 0] += body["timeListened"] as? Double ?? 0
      if let place = body["currentTime"] as? Double, let itemID = state.sessions[session] {
        state.places[itemID] = place
      }
    }
  }

  private func receiveLocal(_ body: [String: Any]) -> HTTPResponse {
    let sessions = body["sessions"] as? [[String: Any]] ?? []
    state.withValue { state in
      for session in sessions {
        guard let id = session["id"] as? String, let itemID = session["libraryItemId"] as? String else { continue }
        state.localListened[id] = (itemID, session["timeListening"] as? Double ?? 0)
        if let place = session["currentTime"] as? Double { state.places[itemID] = place }
      }
    }
    return Self.response(
      200,
      ["results": sessions.map { ["id": $0["id"] ?? "", "success": true, "progressSynced": true] as [String: Any] }])
  }

  private static let tracks: [(index: Int, start: Double, duration: Double)] = [(1, 0, 100), (2, 100, 150)]

  private static func detail(itemID: String) -> [String: Any] {
    [
      "id": itemID, "libraryId": "library", "mediaType": "book",
      "media": [
        "metadata": ["title": itemID], "duration": SimulatedBook.duration,
        "audioFiles": tracks.map { track -> [String: Any] in
          [
            "index": track.index, "ino": "10\(track.index)", "duration": track.duration, "mimeType": "audio/mp4",
            "metadata": ["size": 40],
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
