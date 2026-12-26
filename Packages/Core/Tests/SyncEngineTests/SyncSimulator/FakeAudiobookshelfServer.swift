import Foundation

/// The sync simulator's server: the progress, session and listening-total behaviour of a real
/// Audiobookshelf, for one user, with nothing canned. `FakeAudiobookshelfServerTests` replays every
/// measured scenario against it (2.35.1 and 2.39.0). A behaviour no scenario covers must be measured
/// with `Scripts/sync-simulator-server-probe.py` before a rule failure that turns on it is believed.
///
/// The HTTP layer is `FakeAudiobookshelfServer+HTTP.swift`; this file is the model.
actor FakeAudiobookshelfServer {
  struct Book: Sendable, Equatable {
    var id = "book-1"
    var title = "Simulated Book"
    var duration: Double = 7200
    /// Set for a podcast episode: the library item it belongs to. `id` is then the episode's.
    var showID: String?

    var libraryItemID: String { showID ?? id }
    var fileID: String { "file-\(id)" }
    var episodeID: String? { showID == nil ? nil : id }
  }

  /// One `mediaProgresses` row. Times are epoch milliseconds, as the server stores and sends them.
  /// Listening and reading share it, and its one `updatedAt`.
  struct ProgressRow: Sendable, Equatable {
    let id: String
    /// The `Book.id` it is for, which is the episode's own for an episode.
    let itemID: String
    var currentTime: Double
    var duration: Double
    /// Kept apart from `currentTime`, as the server does.
    var progress: Double
    var isFinished: Bool
    var ebookProgress: Double
    var ebookLocation: String?
    var finishedAt: Int64?
    var updatedAt: Int64
    let startedAt: Int64
  }

  struct ProgressUpdate: Sendable, Equatable {
    var currentTime: Double?
    var duration: Double?
    var progress: Double?
    var isFinished: Bool?
    var ebookProgress: Double?
    var ebookLocation: String?
    var lastUpdate: Int64?
  }

  /// A session held in memory between `/play` and `/close`. A restart forgets it.
  struct OpenSession: Sendable, Equatable {
    let id: String
    let itemID: String
    let deviceID: String
    var currentTime: Double
    var timeListening: Double
  }

  struct LocalSession: Sendable, Equatable {
    var id: String
    var itemID: String
    var currentTime: Double
    var timeListening: Double
    var updatedAt: Int64
  }

  let books: [String: Book]
  private let now: @Sendable () -> Date
  private(set) var rows: [String: ProgressRow] = [:]
  private(set) var openSessions: [String: OpenSession] = [:]
  /// Each saved session's total. The sum is what listening statistics report.
  private(set) var savedListening: [String: Double] = [:]
  /// Every row deleted, in order.
  private(set) var deletedRows: [ProgressRow] = []
  /// The books whose page or finished mark was sent again as it already was. The server answers 200
  /// and does not stamp the row (measured), so its sender takes the row to be newer than it is.
  private(set) var unchangedSaves: [(itemID: String, updatedAt: Int64)] = []
  private var rowCount = 0
  private var sessionCount = 0
  /// Requests the model has no answer for. A run with any is not evidence of anything.
  private(set) var unsupported: [String] = []

  /// Something no real server does, planted to prove that the rules see it.
  enum Fault: Sendable {
    /// Listening counts twice once the server has restarted.
    case countsTwiceAfterRestart
    /// Playing one book moves it to the place of the book that device had open.
    case mixesUpBooks
    /// Listening to one book also moves the last one this device played.
    case movesTheBookBefore
    /// A page turned moves the audiobook to the same fraction.
    case readingMovesListening
    /// Saving a listening place puts back the page before the last one. Forgetting the page altogether
    /// would show less: the app asks the reader about a place that falls to nothing.
    case listeningRestoresAnOldPage
    /// An older reading place sent with its own time is ignored, though the answer is 200.
    case dropsStampedReading
    /// A place in any episode of a show is saved as the first one's.
    case mixesUpEpisodes
  }

  private let fault: Fault?
  private var hasRestarted = false
  /// Each device's last synced session. Only the fault that mixes up books reads it.
  private var lastPlace: [String: OpenSession] = [:]

  /// Only the fault that puts back an old page reads it.
  private var pageBefore: [String: Double] = [:]

  init(books: [Book] = [Book()], fault: Fault? = nil, now: @escaping @Sendable () -> Date) {
    self.fault = fault
    self.books = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
    self.now = now
  }

  var date: Date { now() }
  var totalListened: Double { savedListening.values.reduce(0, +) }

  func book(libraryItemID: String, episodeID: String?) -> Book? {
    guard let book = books[episodeID ?? libraryItemID] else { return nil }
    return book.libraryItemID == libraryItemID && book.episodeID == episodeID ? book : nil
  }

  func reportUnsupported(_ request: String) {
    unsupported.append(request)
  }

  private var nowMilliseconds: Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }

  // MARK: - Progress rows

  func patchProgress(itemID: String, update: ProgressUpdate) {
    var (itemID, update) = (itemID, update)
    if fault == .mixesUpEpisodes, let show = books[itemID]?.showID {
      itemID = books.values.filter { $0.showID == show }.map(\.id).min() ?? itemID
    }
    if let fraction = update.ebookProgress {
      if fault == .readingMovesListening { update.currentTime = fraction * (books[itemID]?.duration ?? 0) }
      if fault == .dropsStampedReading, update.lastUpdate != nil { return }
      pageBefore[itemID] = rows[itemID]?.ebookProgress
    } else if fault == .listeningRestoresAnOldPage, update.currentTime != nil {
      update.ebookProgress = pageBefore[itemID]
    }
    guard let row = rows[itemID] else {
      createRow(itemID: itemID, update: update)
      return
    }
    let after = applied(update, to: row)
    rows[itemID] = after
    if after == row, update.currentTime == nil, update.lastUpdate == nil {
      unchangedSaves.append((itemID, row.updatedAt))
    }
  }

  /// DELETE is addressed by the row's own id, never the item's. False is a 404.
  func deleteProgress(rowID: String) -> Bool {
    guard let row = rows.values.first(where: { $0.id == rowID }) else { return false }
    rows[row.itemID] = nil
    deletedRows.append(row)
    return true
  }

  /// A new row ignores `lastUpdate` and skips the near-the-end check.
  private func createRow(itemID: String, update: ProgressUpdate) {
    rowCount += 1
    let isFinished = update.isFinished ?? false
    rows[itemID] = ProgressRow(
      id: "progress-\(rowCount)", itemID: itemID, currentTime: update.currentTime ?? 0,
      duration: update.duration ?? 0, progress: isFinished ? 1 : update.progress ?? 0,
      isFinished: isFinished, ebookProgress: update.ebookProgress ?? 0, ebookLocation: update.ebookLocation,
      finishedAt: isFinished ? nowMilliseconds : nil,
      updatedAt: nowMilliseconds, startedAt: nowMilliseconds)
  }

  /// `MediaProgress.applyProgressUpdate`. Never compares times: the write always applies. The row
  /// is stamped only when a stored field changes, or with the caller's `lastUpdate`.
  private func applied(_ update: ProgressUpdate, to before: ProgressRow) -> ProgressRow {
    var row = before
    var position = update.currentTime
    if let isFinished = update.isFinished {
      if isFinished, before.isFinished == false {
        row.finishedAt = nowMilliseconds
        row.progress = 1
      } else if isFinished == false, before.isFinished {
        row.finishedAt = nil
        row.progress = 0
        row.currentTime = 0
        position = nil
      }
      row.isFinished = isFinished
    }
    // The server compares the sent fraction with one worked out from the row's own duration, and
    // saves on a difference even when the stored fraction already matches.
    var mustStamp = false
    if update.isFinished == nil, let progress = update.progress, progress != Self.fraction(of: before) {
      row.progress = min(max(progress, 0), 1)
      mustStamp = true
    }
    row.duration = update.duration ?? row.duration
    row.currentTime = position ?? row.currentTime
    row.ebookProgress = update.ebookProgress ?? row.ebookProgress
    row.ebookLocation = update.ebookLocation ?? row.ebookLocation

    // No duration means no near-the-end check, so a finish that also moves such a row un-finishes it.
    let isNearEnd = row.duration > 0 && row.duration - row.currentTime < 10
    if row.isFinished == false, isNearEnd {
      row.isFinished = true
      row.finishedAt = row.finishedAt ?? nowMilliseconds
      row.progress = 1
    } else if row.isFinished, row.currentTime != before.currentTime, isNearEnd == false {
      row.isFinished = false
      row.finishedAt = nil
    }
    if mustStamp || row != before { row.updatedAt = nowMilliseconds }
    if let lastUpdate = update.lastUpdate { row.updatedAt = lastUpdate }
    return row
  }

  private static func fraction(of row: ProgressRow) -> Double {
    row.duration > 0 ? min(max(row.currentTime / row.duration, 0), 1) : 0
  }

  // MARK: - Online sessions

  /// Opens a session at the row's position (0 when finished or absent) and touches no row. Any other
  /// session the same device has open is saved and closed.
  func play(itemID: String, deviceID: String) -> OpenSession? {
    guard books[itemID] != nil else { return nil }
    for session in openSessions.values where session.deviceID == deviceID {
      save(session)
      openSessions[session.id] = nil
    }
    if fault == .mixesUpBooks, let last = lastPlace[deviceID], last.itemID != itemID {
      patchProgress(itemID: itemID, update: .init(currentTime: last.currentTime))
    }
    sessionCount += 1
    let row = rows[itemID]
    let session = OpenSession(
      id: "session-\(sessionCount)", itemID: itemID, deviceID: deviceID,
      currentTime: row.map { $0.isFinished ? 0 : $0.currentTime } ?? 0, timeListening: 0)
    openSessions[session.id] = session
    return session
  }

  /// Adds listening and writes the position with no recency check. False is a 404.
  func sync(sessionID: String, currentTime: Double, timeListened: Double, duration: Double?) -> Bool {
    guard var session = openSessions[sessionID], let book = books[session.itemID] else { return false }
    session.currentTime = currentTime
    session.timeListening += fault == .countsTwiceAfterRestart && hasRestarted ? timeListened * 2 : timeListened
    openSessions[sessionID] = session
    if fault == .movesTheBookBefore, let last = lastPlace[session.deviceID], last.itemID != session.itemID {
      patchProgress(itemID: last.itemID, update: .init(currentTime: currentTime))
    } else {
      lastPlace[session.deviceID] = session
    }
    patchProgress(
      itemID: session.itemID, update: Self.sessionUpdate(currentTime: currentTime, book: book, duration: duration))
    save(session)
    return true
  }

  /// A body syncs first; without one, progress is left alone. False is a 404.
  func close(sessionID: String, body: (currentTime: Double, timeListened: Double, duration: Double?)?) -> Bool {
    guard let session = openSessions[sessionID] else { return false }
    if let body {
      _ = sync(
        sessionID: sessionID, currentTime: body.currentTime, timeListened: body.timeListened,
        duration: body.duration)
    } else {
      save(session)
    }
    openSessions[sessionID] = nil
    return true
  }

  func restart() {
    hasRestarted = true
    openSessions = [:]
  }

  /// Saves the in-memory total over whatever is stored, including a larger `local-all` one. A session
  /// with no listening is never saved.
  private func save(_ session: OpenSession) {
    guard session.timeListening != 0 else { return }
    savedListening[session.id] = session.timeListening
  }

  private static func sessionUpdate(
    currentTime: Double, book: Book, duration: Double? = nil, lastUpdate: Int64? = nil
  ) -> ProgressUpdate {
    ProgressUpdate(
      currentTime: currentTime, duration: duration.flatMap { $0 == 0 ? nil : $0 } ?? book.duration,
      progress: min(max(currentTime / book.duration, 0), 1), lastUpdate: lastUpdate)
  }

  // MARK: - Offline sessions

  /// Replaces the stored total, then applies the position unless the row is strictly newer. An open
  /// session of the same id keeps its own total. Returns `progressSynced`, or nil for an unknown item.
  func syncLocal(_ session: LocalSession) -> Bool? {
    guard let book = books[session.itemID] else { return nil }
    savedListening[session.id] = session.timeListening
    if let row = rows[session.itemID], row.updatedAt > session.updatedAt { return false }
    patchProgress(
      itemID: session.itemID,
      update: Self.sessionUpdate(currentTime: session.currentTime, book: book, lastUpdate: session.updatedAt))
    return true
  }
}
