import Foundation
import TestSupport
import WatchProtocol

@testable import ABSApi
@testable import WatchPlayback

/// Something the Watch's wearer or its network does.
enum SimulatedWatchEvent: Sendable, Equatable {
  /// Play on a book, which carries on when it is the one already loaded, and then listening.
  case listen(seconds: Int, book: Int = 1)
  case seek(to: Int)
  case pause
  case close
  /// The app comes to the foreground, which reads the server's progress and uploads.
  case open
  case relaunch
  case goOffline
  case comeOnline
  case fail(SimulatedRoute, SimulatedFailure)
}

/// An Apple Watch with every book downloaded, which talks to the server on its own.
///
/// Its rows, their lifecycle, the choice of where to start and the upload plan are the app's. Tests cannot
/// reach the controllers that join them, so this repeats, as briefly as it can, what these do:
/// `WatchPlaybackController` (`prepare`, `sharedResumePosition`, `startTicker` and the effects of
/// `WatchPlaybackMachine`) and `WatchOfflineSyncController.performOfflineReconciliation`. Change them together.
final class SimulatedWatch {
  /// What it has in the player, which dies with the process.
  struct Player {
    let book: SimulatedBook
    let lifecycle: WatchLocalProgressLifecycle
    var position: Double
    var isPlaying = false
    var playedSinceCheckpoint: Double = 0
  }

  /// Numbered after the phones.
  let index: Int
  let connection = SimulatedConnection()
  var moves: [SimulatedMove] = []
  /// Starts whose place the server settles: it answered, and it already had all this Watch's listening.
  var starts: [SimulatedStart] = []
  /// Every tick is saved as it is reported, so a kill loses none of it.
  private(set) var reportedListening: Double = 0

  private let titles: [SimulatedBook]
  private let server: FakeAudiobookshelfServer
  let clock: SimulatedClock
  private let client: ABSClient
  private let account: TokenAccount
  let stamp: WatchAccountStamp
  private let folder: URL
  private(set) var store: WatchOfflineProgressStore
  /// Both are kept over a relaunch.
  private let places: WatchServerProgressFile
  private(set) var bookmark: (book: SimulatedBook, position: Double, listenedAt: Date?)?

  var player: Player?
  var listening = WatchListeningClock()
  /// Decides what each request does in a history with a link to the phone, where one can arrive during another.
  var machine = WatchPlaybackMachine()
  /// Upload runs so far, whether or not each reached the server. The phone is told after every one.
  private(set) var uploadRuns = 0
  private var serverRows: [MediaProgress] = []
  /// Whether the last question had a complete answer, which is what the next start's own would get.
  private var hasAnswer = false

  init(
    index: Int, titles: [SimulatedBook], world: FakeSyncClock, server: FakeAudiobookshelfServer,
    scope: OnDiskDatabaseScope, record: @escaping @Sendable (SimulatedRequest) -> Void
  ) throws {
    self.index = index
    self.titles = titles
    self.server = server
    let clock = SimulatedClock(world: world)
    let names = Locked<[String: String]>([:])
    self.clock = clock
    let url = URL(string: "https://simulator.example.test")!
    account = try TokenAccount(credentialNamespace: "watch", userID: "user-1")
    let tokens = InMemoryTokenStore()
    try tokens.save(TokenPair(accessToken: "simulated-access", refreshToken: "simulated-refresh"), for: account)
    client = ABSClient(
      server: try ABSServerConfig(url: url),
      httpClient: SimulatedLink(
        device: index, connection: connection, server: server, world: world,
        record: { request in record(names.withValue { Self.naming(request, with: &$0) }) }, die: { _ in }),
      tokenStore: tokens, boundAccount: account, now: { clock.now() })
    stamp = try WatchAccountRecord(serverURL: url, userID: "user-1").authenticatedStamp()
    folder = scope.url("watch")
    places = WatchServerProgressFile(
      directory: folder.appendingPathComponent("ServerProgress"), accountStamp: stamp)
    store = try WatchOfflineProgressStore(rootURL: folder, accountStamp: stamp, now: { clock.now() })
  }

  /// The store's session ids are random. Numbered in the order they are sent, two runs read the same.
  private static func naming(_ request: SimulatedRequest, with names: inout [String: String]) -> SimulatedRequest {
    var body = request.body
    for match in request.body.matches(of: /"id":"([0-9a-f-]{36})"/) {
      let id = String(match.1)
      let name = names[id] ?? "watch-session-\(names.count + 1)"
      names[id] = name
      body = body.replacingOccurrences(of: id, with: name)
    }
    return SimulatedRequest(
      device: request.device, route: request.route, method: request.method, path: request.path, body: body,
      status: request.status, reachedServer: request.reachedServer)
  }

  var isPlaying: Bool { player?.isPlaying == true }

  // MARK: - Playing

  func play(_ book: SimulatedBook) async throws {
    if let player, player.book == book {
      guard player.isPlaying == false else { return }
      if let shared = await catchUp(book, from: player.position) { self.player?.position = shared }
    } else {
      try await close()
      try await load(book)
    }
    guard let player else { return }
    try await player.lifecycle.play(at: player.position)
    self.player?.isPlaying = true
    listening.noteListening(book.onWatch, at: clock.now())
  }

  /// `prepare`. A place handed over by the phone is used without asking the server.
  func load(_ book: SimulatedBook, handoff: Double? = nil) async throws {
    let rows = await store.allSessions()
    let hasUnsent = await state(of: book).hasUnsent
    let hasAnswer = handoff == nil ? await refresh() : false
    let start = start(of: book, rows: rows, hasServerAnswer: hasAnswer, handoff: handoff)
    if handoff != nil { note(.seek, start...start, in: book) }
    if hasAnswer, hasUnsent == false {
      let row = await server.rows[book.id]
      let place = row.map { $0.isFinished ? 0 : $0.currentTime } ?? 0
      let isSame = abs(start - place) <= WatchResumePosition.samePlaceTolerance
      starts.append(SimulatedStart(device: index, shown: isSame ? start : place, started: start, serverPlace: nil))
    }
    let shared = WatchResumeCandidates.row(for: book.onWatch, in: serverRows)
    player = Player(
      book: book,
      lifecycle: WatchLocalProgressLifecycle(
        store: store, selection: book.onWatch, duration: book.duration, sharedPosition: shared?.currentTime,
        sharedObservedAt: shared?.lastUpdate), position: start)
  }

  private func start(
    of book: SimulatedBook, rows: [WatchOfflineProgressSession], hasServerAnswer: Bool, handoff: Double? = nil
  ) -> Double {
    let bookmark = bookmark.map {
      WatchResumeCandidates.Bookmark(
        selection: $0.book.onWatch, position: $0.position,
        listenedAt: listening.lastListened($0.book.onWatch) ?? $0.listenedAt)
    }
    return WatchResumeCandidates.start(
      for: book.onWatch, handoff: handoff, rows: rows, bookmark: bookmark,
      serverRows: serverRows, hasServerAnswer: hasServerAnswer, now: clock.now())
  }

  /// `saveBookmark`.
  func keepBookmark(_ book: SimulatedBook, at position: Double) {
    let known = bookmark?.book == book ? bookmark?.listenedAt : nil
    bookmark = (book, position, listening.lastListened(book.onWatch) ?? known)
  }

  func catchUp(_ book: SimulatedBook, from position: Double) async -> Double? {
    let local = WatchResumePosition.Candidate(
      position: position, listenedAt: listening.lastListened(book.onWatch))
    await refresh()
    guard let shared = WatchResumeCandidates.shared(for: book.onWatch, in: serverRows, now: clock.now()),
      WatchResumePosition.sharedSupersedes(local: local, shared: shared)
    else { return nil }
    return shared.finished ? 0 : shared.position
  }

  /// `endsItself` is false when a machine is told that the audio ended.
  func hear(_ seconds: Double, endsItself: Bool = true) async throws {
    guard var player, player.isPlaying else { return }
    let start = player.position
    player.position = min(player.book.duration, start + seconds)
    let listened = player.position - start
    player.playedSinceCheckpoint += listened
    reportedListening += listened
    note(.listen, start...player.position, in: player.book)
    guard player.position < player.book.duration || endsItself == false else {
      self.player = player
      return try await end(listened: listened)
    }
    try await player.lifecycle.record(position: player.position, listened: listened)
    keepBookmark(player.book, at: player.position)
    let isDue = player.playedSinceCheckpoint >= WatchUploadScheduler.checkpointInterval
    if isDue { player.playedSinceCheckpoint = 0 }
    self.player = player
    guard isDue else { return }
    if try await player.lifecycle.checkpoint(at: player.position, listened: 0, now: clock.now()) == .upload {
      await upload()
    }
  }

  func seek(to target: Double) async throws {
    guard let player else { return }
    let target = min(max(target, 0), player.book.duration)
    self.player?.position = target
    note(.seek, target...target, in: player.book)
    listening.noteListening(player.book.onWatch, at: clock.now())
    if try await player.lifecycle.seek(to: target) == .upload { await upload() }
  }

  func pause() async throws {
    guard let player, player.isPlaying else { return }
    self.player?.isPlaying = false
    self.player?.playedSinceCheckpoint = 0
    listening.noteListening(player.book.onWatch, at: clock.now())
    if try await player.lifecycle.pause(at: player.position, listened: 0) == .upload { await upload() }
  }

  /// Stop, or another book taking over. The upload that follows is asked for whether or not a row closed.
  func close() async throws {
    guard let player else { return }
    if player.isPlaying { listening.noteListening(player.book.onWatch, at: clock.now()) }
    keepBookmark(player.book, at: player.position)
    self.player = nil
    _ = try await player.lifecycle.stop(at: player.position, listened: 0, finished: false)
    await upload()
  }

  private func end(listened: Double) async throws {
    guard let player else { return }
    listening.noteListening(player.book.onWatch, at: clock.now())
    keepBookmark(player.book, at: 0)
    self.player = nil
    _ = try await player.lifecycle.stop(at: player.position, listened: listened, finished: true)
    await upload()
  }

  func note(_ kind: SimulatedMove.Kind, _ places: ClosedRange<Double>, in book: SimulatedBook) {
    moves.append(SimulatedMove(device: index, book: book, kind: kind, places: places))
  }

  // MARK: - Syncing

  /// Coming to the foreground.
  func open() async {
    await refresh()
    await upload()
  }

  func comeOnline() async {
    connection.isOnline = true
    await upload()
  }

  func relaunch() async throws {
    let clock = clock
    player = nil
    machine = WatchPlaybackMachine()
    listening = WatchListeningClock()
    serverRows = places.load()
    hasAnswer = false
    store = try WatchOfflineProgressStore(rootURL: folder, accountStamp: stamp, now: { clock.now() })
    await open()
  }

  /// Returns whether the server answered. Without an answer the Watch keeps the rows it has.
  @discardableResult
  private func refresh() async -> Bool {
    let read = try? await client.fetchUserProgressSnapshot(account: account)
    hasAnswer = read?.isComplete == true
    if let read {
      serverRows = read.progress
      try? places.save(serverRows)
    }
    return hasAnswer
  }

  /// `performOfflineReconciliation`.
  func upload() async {
    uploadRuns += 1
    do {
      let snapshot = try await client.fetchUserProgressSnapshot(account: account)
      let open = Set([await player?.lifecycle.openRowID].compactMap { $0 })
      let plan = WatchOfflineReconciliationPlan(
        local: await store.allSessions(), remote: snapshot.progress, open: open,
        uploaded: await store.uploadedPositions, now: clock.now())
      var eligible = await store.apply(plan)
      var hasUploaded = false
      while true {
        let batch = try await store.pendingUploadBatch(eligibleIDs: eligible)
        if batch.isEmpty { break }
        eligible.subtract(batch.compactMap { UUID(uuidString: $0.id) })
        let result = try await client.syncLocalSessions(account: account, sessions: batch)
        try await store.acknowledge(result)
        hasUploaded = true
        let accepted = WatchAcceptedUploads(batch: batch, outcome: result)
        for session in accepted.needingAFinish(after: snapshot.progress) {
          try? await client.markFinished(account: account, session: session)
        }
        serverRows = accepted.applied(to: serverRows)
        try? places.save(serverRows)
      }
      if hasUploaded { await refresh() }
    } catch {
      try? await store.releaseUploadBatch()
    }
  }

  // MARK: - Reading state

  /// In the books' order. A book's place is where Play would start it.
  func state() async -> [SimulatedDeviceState] {
    var states: [SimulatedDeviceState] = []
    for book in titles { states.append(await state(of: book)) }
    return states
  }

  private func state(of book: SimulatedBook) async -> SimulatedDeviceState {
    var state = SimulatedDeviceState()
    let rows = await store.allSessions()
    let shared = WatchResumeCandidates.row(for: book.onWatch, in: serverRows)
    state.position =
      player?.book == book ? player?.position ?? 0 : start(of: book, rows: rows, hasServerAnswer: hasAnswer)
    if let shared, let place = shared.currentTime {
      // A finished book starts again from 0, and a place the Watch calls the same is the same.
      state.isFinished = shared.isFinished
      let isSame = abs(state.position - place) <= WatchResumePosition.samePlaceTolerance
      if isSame || (shared.isFinished && state.position == 0) { state.position = place }
    }
    state.readingPosition = (shared?.ebookProgress ?? 0) * book.duration
    state.serverProgressID = shared?.serverProgressID
    state.asksBeforeStarting = true
    let own = rows.filter { $0.selection == book.onWatch }
    if state.position == 0, player?.book != book,
      let finish = own.max(by: { $0.effectiveLastListenedAt < $1.effectiveLastListenedAt }), finish.isFinished,
      finish.hasProgressToSend
    {
      state.isFinished = true
      state.position = finish.currentPosition
    }
    state.unsentListening = own.reduce(0) { $0 + $1.timeListening }
    state.queued = own.filter(\.hasProgressToSend).map {
      .init(kind: "localSessionUpload", state: .pending, reachedAt: $0.updatedAt, medium: .listening)
    }
    return state
  }
}

extension SimulatedBook {
  var onWatch: WatchSelection { .audiobookshelf(itemID: libraryItemID, episodeID: episodeID) }
}
