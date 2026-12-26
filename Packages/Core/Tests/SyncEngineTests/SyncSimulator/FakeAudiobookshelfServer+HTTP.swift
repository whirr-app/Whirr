import ABSApi
import Foundation

/// The routes progress sync and a library refresh use. Anything else is a 404 recorded in
/// `unsupported`, so a client that starts calling something new fails the run instead of quietly
/// reading "not found".
extension FakeAudiobookshelfServer {
  static let libraryID = "library-1"
  static let showID = "show-1"
  static let showTitle = "Simulated Show"
  static let fileSize = 64

  func respond(to request: HTTPRequest) -> HTTPResponse {
    let path = request.url.path.split(separator: "/").map(String.init)
    switch (request.method, path.count) {
    case (.get, _) where path == ["api", "libraries"]: return librariesResponse()
    case (.get, 4) where path.starts(with: ["api", "libraries", Self.libraryID]) && path[3] == "items":
      return itemsResponse(url: request.url)
    case (.get, _) where path == ["api", "me"]: return meResponse()
    // Measured: every supported version answers 404 here.
    case (.get, _) where path == ["api", "sessions", "open"]: return reply(status: 404)
    case (.delete, 4) where path.starts(with: ["api", "me", "progress"]):
      return reply(status: deleteProgress(rowID: path[3]) ? 200 : 404)
    case (_, 4...5) where path.starts(with: ["api", "me", "progress"]):
      return progressResponse(request, of: book(libraryItemID: path[3], episodeID: path.dropFirst(4).first))
    case (.get, 3) where path.starts(with: ["api", "items"]): return showResponse(request, id: path[2])
    case (.post, 4...5) where path.starts(with: ["api", "items"]) && path[3] == "play":
      return playResponse(request, of: book(libraryItemID: path[2], episodeID: path.dropFirst(4).first))
    case (.post, _) where path == ["api", "session", "local-all"]: return localAllResponse(request)
    case (.get, 3) where path.starts(with: ["api", "session"]): return sessionResponse(id: path[2])
    case (.post, 4) where path.starts(with: ["api", "session"]):
      return sessionWriteResponse(request, id: path[2], operation: path[3])
    default: return unsupportedResponse(request)
    }
  }

  // MARK: - Library reads

  private func librariesResponse() -> HTTPResponse {
    let isPodcast = books.values.contains { $0.showID != nil }
    return reply([
      "libraries": [["id": Self.libraryID, "name": "Simulated", "mediaType": isPodcast ? "podcast" : "book"]]
    ])
  }

  private func itemsResponse(url: URL) -> HTTPResponse {
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let page = query.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 0
    let limit = query.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 100
    let sorted = books.values.sorted { $0.id < $1.id }
    let shows = Set(sorted.compactMap(\.showID)).sorted().map { show in
      Self.show(show, media: ["numEpisodes": sorted.count { $0.showID == show }])
    }
    let items = shows + sorted.filter { $0.showID == nil }.map(Self.minifiedItem)
    return reply(["results": page > 0 ? [] : items, "total": items.count, "limit": limit, "page": page])
  }

  /// The expanded item, for a show only: nothing here opens a book's page.
  private func showResponse(_ request: HTTPRequest, id: String) -> HTTPResponse {
    let episodes = books.values.filter { $0.showID == id }.sorted { $0.id < $1.id }
    guard episodes.isEmpty == false else { return unsupportedResponse(request) }
    return reply(Self.show(id, media: ["episodes": episodes.map(Self.episode)]))
  }

  private static func show(_ id: String, media: [String: Any]) -> [String: Any] {
    let metadata = ["title": showTitle, "author": "Simulated Author"]
    return [
      "id": id, "libraryId": libraryID, "mediaType": "podcast",
      "media": media.merging(["metadata": metadata]) { $1 },
    ]
  }

  private static func episode(_ book: Book) -> [String: Any] {
    [
      "id": book.id, "title": book.title, "duration": book.duration, "size": fileSize,
      "audioTrack": ["contentUrl": contentURL(of: book), "mimeType": "audio/mpeg"],
      "audioFile": [
        "index": 1, "ino": book.fileID, "duration": book.duration, "mimeType": "audio/mpeg",
        "metadata": ["size": fileSize],
      ] as [String: Any],
    ]
  }

  private static func contentURL(of book: Book) -> String {
    "/api/items/\(book.libraryItemID)/file/\(book.fileID)"
  }

  private static func minifiedItem(_ book: Book) -> [String: Any] {
    [
      "id": book.id, "libraryId": libraryID, "mediaType": "book",
      "media": [
        "duration": book.duration, "metadata": ["title": book.title, "authorName": "Simulated Author"],
      ] as [String: Any],
    ]
  }

  private func meResponse() -> HTTPResponse {
    reply([
      "id": "user-1", "username": "simulator", "bookmarks": [] as [Any],
      "seriesHideFromContinueListening": [] as [Any],
      "mediaProgresses": rows.values.sorted { $0.id < $1.id }.map(json),
    ])
  }

  // MARK: - Progress

  private func progressResponse(_ request: HTTPRequest, of book: Book?) -> HTTPResponse {
    guard let book else { return unsupportedResponse(request) }
    switch request.method {
    case .get:
      guard let row = rows[book.id] else { return reply(status: 404) }
      return reply(json(row))
    case .patch:
      let known: Set = [
        "currentTime", "duration", "progress", "isFinished", "ebookProgress", "ebookLocation", "lastUpdate",
      ]
      guard let body = Self.object(request), Set(body.keys).isSubset(of: known) else {
        return unsupportedResponse(request)
      }
      patchProgress(
        itemID: book.id,
        update: ProgressUpdate(
          currentTime: Self.number(body["currentTime"]), duration: Self.number(body["duration"]),
          progress: Self.number(body["progress"]), isFinished: body["isFinished"] as? Bool,
          ebookProgress: Self.number(body["ebookProgress"]), ebookLocation: body["ebookLocation"] as? String,
          lastUpdate: Self.number(body["lastUpdate"]).map { Int64($0.rounded()) }))
      return reply(status: 200)
    default:
      return unsupportedResponse(request)
    }
  }

  private func json(_ row: ProgressRow) -> [String: Any] {
    let book = books[row.itemID]
    return [
      "id": row.id, "userId": "user-1", "libraryItemId": book?.libraryItemID ?? row.itemID,
      "episodeId": book?.episodeID.map { $0 as Any } ?? NSNull(), "mediaItemId": "media-\(row.itemID)",
      "mediaItemType": book?.episodeID == nil ? "book" : "podcastEpisode", "duration": row.duration,
      "progress": row.progress, "currentTime": row.currentTime, "isFinished": row.isFinished,
      "hideFromContinueListening": false, "ebookProgress": row.ebookProgress,
      "ebookLocation": row.ebookLocation.map { $0 as Any } ?? NSNull(),
      "lastUpdate": row.updatedAt, "startedAt": row.startedAt,
      "finishedAt": row.finishedAt.map { $0 as Any } ?? NSNull(),
    ]
  }

  // MARK: - Sessions

  private func playResponse(_ request: HTTPRequest, of book: Book?) -> HTTPResponse {
    let device = Self.object(request)?["deviceInfo"] as? [String: Any]
    guard let deviceID = device?["deviceId"] as? String, let book,
      let session = play(itemID: book.id, deviceID: deviceID)
    else { return unsupportedResponse(request) }
    return reply(Self.json(session, book: book))
  }

  private func sessionResponse(id: String) -> HTTPResponse {
    guard let session = openSessions[id], let book = books[session.itemID] else { return reply(status: 404) }
    return reply(Self.json(session, book: book))
  }

  private func sessionWriteResponse(_ request: HTTPRequest, id: String, operation: String) -> HTTPResponse {
    let body = Self.object(request)
    let currentTime = Self.number(body?["currentTime"])
    let timeListened = Self.number(body?["timeListened"])
    let duration = Self.number(body?["duration"])
    switch (operation, currentTime, timeListened) {
    case ("sync", let currentTime?, let timeListened?):
      let found = sync(sessionID: id, currentTime: currentTime, timeListened: timeListened, duration: duration)
      return reply(status: found ? 200 : 404)
    case ("close", let currentTime?, let timeListened?):
      return reply(status: close(sessionID: id, body: (currentTime, timeListened, duration)) ? 200 : 404)
    case ("close", nil, nil) where body?.isEmpty != false:
      return reply(status: close(sessionID: id, body: nil) ? 200 : 404)
    default:
      return unsupportedResponse(request)
    }
  }

  private func localAllResponse(_ request: HTTPRequest) -> HTTPResponse {
    guard let sessions = Self.object(request)?["sessions"] as? [[String: Any]] else {
      return unsupportedResponse(request)
    }
    var results: [[String: Any]] = []
    for wire in sessions {
      guard let id = wire["id"] as? String, let itemID = wire["libraryItemId"] as? String,
        let currentTime = Self.number(wire["currentTime"]), let listened = Self.number(wire["timeListening"]),
        let updatedAt = Self.number(wire["updatedAt"])
      else { return unsupportedResponse(request) }
      let book = book(libraryItemID: itemID, episodeID: wire["episodeId"] as? String)
      let session = LocalSession(
        id: id, itemID: book?.id ?? "", currentTime: currentTime, timeListening: listened,
        updatedAt: Int64(updatedAt.rounded()))
      if let progressSynced = syncLocal(session) {
        results.append(["id": id, "success": true, "progressSynced": progressSynced])
      } else {
        results.append(["id": id, "success": false, "error": "Media item not found"])
      }
    }
    return reply(["results": results])
  }

  private static func json(_ session: OpenSession, book: Book) -> [String: Any] {
    [
      "id": session.id, "libraryItemId": book.libraryItemID,
      "episodeId": book.episodeID.map { $0 as Any } ?? NSNull(),
      "mediaType": book.episodeID == nil ? "book" : "podcast", "displayTitle": book.title,
      "duration": book.duration, "currentTime": session.currentTime, "timeListening": session.timeListening,
      "playMethod": 0, "deviceInfo": ["deviceId": session.deviceID], "chapters": [] as [Any],
      "audioTracks": [
        [
          "index": 1, "startOffset": 0, "duration": book.duration, "title": "Track 1",
          "contentUrl": contentURL(of: book), "mimeType": "audio/mpeg",
        ] as [String: Any]
      ],
    ]
  }

  // MARK: - Wire helpers

  private static func object(_ request: HTTPRequest) -> [String: Any]? {
    guard let body = request.body else { return nil }
    return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
  }

  private static func number(_ value: Any?) -> Double? {
    (value as? NSNumber)?.doubleValue
  }

  private func unsupportedResponse(_ request: HTTPRequest) -> HTTPResponse {
    reportUnsupported("\(request.method.rawValue) \(request.routeTemplate)")
    return reply(status: 404)
  }

  private func reply(_ object: Any) -> HTTPResponse {
    // Only literals built in this file reach here, so encoding cannot fail.
    HTTPResponse(statusCode: 200, headers: headers, body: try! JSONSerialization.data(withJSONObject: object))
  }

  private func reply(status: Int) -> HTTPResponse {
    HTTPResponse(statusCode: status, headers: headers, body: Data())
  }

  /// The `Date` header is what gives each client its server clock offset.
  private var headers: [String: String] {
    ["Content-Type": "application/json", "Date": Self.httpDate(date)]
  }

  private static func httpDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return formatter.string(from: date)
  }
}
