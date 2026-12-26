import Foundation
import TestSupport

/// What one run produced. Two runs of a scenario must be equal, traces included.
struct SimulationResult: Sendable, Equatable {
  var failure: SimulationFailure?
  var exemptions: [SimulationRule: Int] = [:]
  /// Kills during a request, by route and whether the server acted.
  var kills: [String: Int] = [:]
  /// How often one book took over from another that was playing.
  var switches = 0
  /// Where the server had each book at the end.
  var places: [Double] = []
  /// Which books the server had as finished at the end.
  var finished: [Bool] = []
  var trace: [String] = []

  var report: String {
    let outcome = failure.map { "\($0.rule.rawValue): \($0.detail)" } ?? "passed"
    return ([outcome] + trace).joined(separator: "\n")
  }
}

/// Plays a scenario against real clients and the fake server, checking the rules as it goes.
///
/// One shared clock moves only here, and events are applied one at a time, each waited out before
/// the next. Nothing reads a random number after the scenario is made.
final class SyncSimulation {
  /// Far from the real date, so anything that reads the system clock is caught.
  static let start = Date(timeIntervalSince1970: 1_750_000_000)
  private static let maximumRounds = 12

  private let scenario: SimulatedScenario
  let clock: FakeSyncClock
  private let server: FakeAudiobookshelfServer
  private let requests = Locked<[SimulatedRequest]>([])
  var devices: [SimulatedDevice] = []
  var watch: SimulatedWatch?
  /// Set when the scenario links the first phone to the Watch.
  var link: SimulatedCompanionLink?
  /// One for each book, in order.
  private var ledgers: [SimulationLedger] = []
  private var readingLedgers: [SimulationLedger] = []
  private var playback = SimulatedPlaybackRules()
  var result = SimulationResult()
  /// Listening logs of processes that have ended.
  private var endedListening = SimulatedListeningLog()
  private var seenRequests = 0
  private var seenDeletions = 0
  private var seenUnchangedSaves = 0

  private init(scenario: SimulatedScenario, fault: FakeAudiobookshelfServer.Fault?) {
    self.scenario = scenario
    let clock = FakeSyncClock(now: Self.start)
    self.clock = clock
    server = FakeAudiobookshelfServer(
      books: scenario.titles.map(\.onServer), fault: fault, now: { clock.now() })
  }

  /// Nil for a number no title has, so an event that names one does nothing.
  func title(_ number: Int) -> SimulatedBook? {
    scenario.titles.first { $0.number == number }
  }

  /// `fault` plants a known bug in the server.
  static func run(
    _ scenario: SimulatedScenario, fault: FakeAudiobookshelfServer.Fault? = nil
  ) async throws -> SimulationResult {
    try await withOnDiskDatabases(named: "sync-simulation") { scope in
      let simulation = SyncSimulation(scenario: scenario, fault: fault)
      do {
        try await simulation.start(in: scope)
        for event in scenario.events { try await simulation.apply(event) }
        try await simulation.checkSettlingIsFinal()
      } catch let failure as SimulationFailure {
        simulation.result.failure = failure
      }
      let read = simulation.readingLedgers.filter { $0.moves.contains { $0.medium == .reading } }
      for ledger in simulation.ledgers + read {
        simulation.result.exemptions.merge(ledger.exemptions, uniquingKeysWith: +)
      }
      simulation.result.switches = simulation.devices.reduce(0) { $0 + $1.switches }
      for book in scenario.titles {
        let row = await simulation.server.rows[book.id]
        simulation.result.places.append(row?.currentTime ?? 0)
        simulation.result.finished.append(row?.isFinished ?? false)
      }
      for device in simulation.devices {
        if device.hasDied { _ = try await device.bury() } else { _ = try await device.kill() }
      }
      return simulation.result
    }
  }

  private func start(in scope: OnDiskDatabaseScope) async throws {
    for (index, isDownloaded) in scenario.downloaded.enumerated() {
      let requests = requests
      devices.append(
        try await SimulatedDevice(
          index: index, titles: scenario.titles, isDownloaded: isDownloaded, world: clock, server: server, scope: scope,
          record: { request in requests.withValue { $0.append(request) } }))
    }
    if scenario.hasWatch {
      let requests = requests
      watch = try SimulatedWatch(
        index: devices.count, titles: scenario.titles, world: clock, server: server, scope: scope,
        record: { request in requests.withValue { $0.append(request) } })
      if scenario.hasLink { link = SimulatedCompanionLink() }
    }
    let samples = try await sample()
    ledgers = zip(scenario.titles, samples).map { SimulationLedger(book: $0, medium: .listening, sample: $1) }
    readingLedgers = zip(scenario.titles, samples).map { SimulationLedger(book: $0, medium: .reading, sample: $1) }
  }

  // MARK: - Events

  private func apply(_ event: SimulatedEvent) async throws {
    if let device = event.device, devices.indices.contains(device) == false { return }
    result.trace.append("\(event)")
    // No two things happen at the same instant.
    try await advance(1)
    switch event {
    case .wait(let seconds): try await wait(seconds)
    case .stockClient(let write, let number):
      if let book = title(number) { await applyStockWrite(write, to: book) }
    case .watch(let event):
      link?.watchUsedAt = clock.now()
      try await apply(event)
      link?.watchUsedAt = clock.now()
    case .link(let event): try await apply(event)
    case .restartServer: await server.restart()
    case .settle: try await settle()
    case .fail(let index, let route, let failure): devices[index].connection.fail(route, failure)
    case .listen(let index, let seconds):
      if link != nil, index == 0 {
        try await playOnPhone(devices[0].book)
      } else {
        await devices[index].play()
      }
      try await observe()
      try await advance(seconds)
    case .openAndClose(let index, let number):
      if let book = title(number) { try await openAndClose(book, on: devices[index]) }
    case .changeSpeed(let index): try await restate(devices[index]) { await $0.changeSpeed() }
    case .finishDownload(let index, let number):
      guard let book = title(number) else { break }
      try await restate(devices[index]) { device in
        _ = try await self.unlessKilled(device) { try await $0.finishDownload(of: book) }
      }
    case .resolve(let index, let choice): try await resolve(choice, on: devices[index])
    case .relaunch(let index): try await relaunch(devices[index])
    default:
      if let index = event.device { try await apply(event, to: devices[index]) }
    }
    try await observe()
    try await runLink()
  }

  private func apply(_ event: SimulatedEvent, to device: SimulatedDevice) async throws {
    switch event {
    case .seek(_, let target): await device.seek(to: Double(target))
    case .pause: await device.pause()
    case .stop: await device.stop()
    case .background: await device.background()
    case .foreground: await device.foreground()
    case .switchTo(_, let number):
      guard let book = title(number) else { return }
      if link != nil, device.index == 0 { try await playOnPhone(book) } else { await device.switchTo(book) }
    case .markFinished(_, let number):
      guard let book = title(number) else { return }
      try await unlessKilled(device) { try await $0.markFinished(book) }
    case .markFinishedInPlace(_, let number):
      guard let book = title(number) else { return }
      try await unlessKilled(device) { try await $0.markFinished(book, knowsLength: false) }
    case .openShow: await device.openShow()
    case .reset(_, let number):
      guard let book = title(number) else { return }
      try await unlessKilled(device) { try await $0.reset(book) }
    case .read(_, let percent, let number):
      guard let book = title(number) else { return }
      try await unlessKilled(device) { try await $0.read(book, percent: percent) }
    case .finishReading(_, let number):
      guard let book = title(number) else { return }
      try await unlessKilled(device) { try await $0.finishReading(book) }
    case .resetReading(_, let number):
      guard let book = title(number) else { return }
      try await unlessKilled(device) { try await $0.resetReading(book) }
    case .goOffline: device.goOffline()
    case .comeOnline: await device.comeOnline()
    case .pull: await device.pull()
    default: break
    }
  }

  private func apply(_ event: SimulatedWatchEvent) async throws {
    guard let watch else { return }
    switch event {
    case .listen(let seconds, let number):
      guard let book = title(number) else { return }
      if link != nil { try await playOnWatch(book) } else { try await watch.play(book) }
      try await observe()
      try await advance(seconds)
    case .seek(let target):
      if link != nil { try await send(.seek(to: Double(target))) } else { try await watch.seek(to: Double(target)) }
    case .pause: try await pause(watch)
    case .close: try await close(watch)
    case .open: await watch.open()
    case .relaunch:
      link?.watchRelaunched()
      try await watch.relaunch()
      if link != nil, watch.placeLeft() != nil { try publishPlayingReport(false) }
    case .goOffline: watch.connection.isOnline = false
    case .comeOnline: await watch.comeOnline()
    case .fail(let route, let failure): watch.connection.fail(route, failure)
    }
  }

  /// A process that dies while it answers may have answered, for either book.
  private func resolve(_ choice: SimulatedEvent.Resolution, on device: SimulatedDevice) async throws {
    let answered = try await unlessKilled(device) { try await $0.resolve(choice) }
    let books = answered.map { book in book.map { [$0] } ?? [] } ?? scenario.titles
    try await observe(resolved: (device.index, books))
  }

  private func openAndClose(_ book: SimulatedBook, on device: SimulatedDevice) async throws {
    let before = try await device.state()
    let first = requests.value.count
    await device.openAndClose(book)
    let samples = try await observe()
    try ledgers[book.number - 1].checkOpenAndClose(
      device: device.index, before: before, after: samples.map { $0.devices[device.index] },
      requests: Array(requests.value[first...]))
  }

  /// Something that makes the player say where it is without having moved.
  private func restate(
    _ device: SimulatedDevice, _ action: (SimulatedDevice) async throws -> Void
  ) async throws {
    let before = try await device.state()
    let isPlaying = device.player.isPlaying
    let first = requests.value.count
    try await action(device)
    let samples = try await observe()
    guard isPlaying == false else { return }
    try SimulationLedger.checkRestating(
      device: device.index, before: before, after: samples.map { $0.devices[device.index] },
      requests: Array(requests.value[first...]))
  }

  /// Runs an action whose process may die under it, which makes the rest of it fail. Nil if it did.
  @discardableResult
  private func unlessKilled<Value>(
    _ device: SimulatedDevice, _ action: (SimulatedDevice) async throws -> Value
  ) async throws -> Value? {
    do { return try await action(device) } catch {
      guard device.hasDied else { throw error }
      return nil
    }
  }

  /// Starts every device that died in this step again. Returns where each had got to.
  private func relaunchTheDead() async throws -> [(device: SimulatedDevice, position: Double)] {
    var deaths: [(device: SimulatedDevice, position: Double)] = []
    // One whose next request is killed too dies again while it launches.
    while let device = devices.first(where: \.hasDied) {
      let left = try await device.bury()
      endedListening = endedListening + left.listening
      let position = left.positions[device.book.number - 1]
      deaths.append((device, position))
      result.trace.append("    device \(device.index) was killed at \(position) in \(device.book.id)")
      result.kills[left.request, default: 0] += 1
      if device.index == 0 { link?.phoneRelaunched() }
      try await device.launch()
    }
    return deaths
  }

  private func relaunch(_ device: SimulatedDevice) async throws {
    let saved = try await device.state()[device.book.number - 1].position
    endedListening = endedListening + (try await device.kill())
    recordKill(of: device, savedPosition: saved)
    if device.index == 0 { link?.phoneRelaunched() }
    try await device.launch()
  }

  /// Only the book in the player can lose anything: a switch saves the other's last place first.
  private func recordKill(of device: SimulatedDevice, savedPosition: Double) {
    ledgers[device.book.number - 1].recordKill(of: device.index, savedPosition: savedPosition)
  }

  private func applyStockWrite(_ write: SimulatedEvent.StockWrite, to book: SimulatedBook) async {
    switch write {
    case .position(let sent):
      let position = min(Double(sent), book.duration)
      // The stock client sends its duration and lets the server stamp the row.
      await server.patchProgress(
        itemID: book.id,
        update: .init(currentTime: position, duration: book.duration, progress: position / book.duration))
      stockMoves.append(SimulatedMove(device: nil, book: book, kind: .seek, places: position...position))
    case .readTo(let percent):
      let place = SimulatedPage(percent: percent)
      await server.patchProgress(
        itemID: book.id, update: .init(ebookProgress: place.fraction, ebookLocation: place.location))
      stockMoves.append(place.move(by: nil, in: book))
    case .finishReading:
      await server.patchProgress(itemID: book.id, update: .init(isFinished: true))
      stockMoves.append(SimulatedMove(device: nil, book: book, kind: .finish, places: 0...0, medium: .reading))
    case .deleteRow:
      guard let row = await server.rows[book.id] else { return }
      _ = await server.deleteProgress(rowID: row.id)
      stockMoves.append(SimulatedMove(device: nil, book: book, kind: .reset, places: 0...0))
      stockMoves.append(SimulatedMove(device: nil, book: book, kind: .reset, places: 0...0, medium: .reading))
    }
  }

  private var stockMoves: [SimulatedMove] = []

  // MARK: - Time

  /// A gap nobody would listen through, unless it is short: playing devices pause first.
  private func wait(_ seconds: Int) async throws {
    if seconds > 600 {
      for device in devices where device.player.isPlaying {
        await device.pause()
        try await observe()
      }
      if let watch, watch.isPlaying {
        try await pause(watch)
        try await observe()
      }
      clock.advance(by: Double(seconds))
      try await runLink()
    } else {
      try await advance(seconds)
    }
  }

  /// Moves time on in the player's steps. Every device still playing hears all of it.
  func advance(_ seconds: Int) async throws {
    var remaining = Double(seconds)
    while remaining > 0 {
      let step = min(SimulatedDevice.tick, remaining)
      remaining -= step
      clock.advance(by: step)
      if let book = watch?.player?.book, watch?.isPlaying == true, devices[0].player.isPlaying, devices[0].book == book
      {
        link?.playedTogether[book.number] = clock.now()
      }
      for device in devices where device.player.isPlaying {
        await device.hear(step)
        try await observe(heard: (device, step))
      }
      if let watch, watch.isPlaying {
        try await watch.hear(step, endsItself: link == nil)
        try await observe()
      }
      try await runLink()
    }
  }

  // MARK: - Observing

  /// One for each book, in order.
  private func sample() async throws -> [SimulationSample] {
    var states: [[SimulatedDeviceState]] = []
    for device in devices { states.append(try await device.state()) }
    if let watch { states.append(await watch.state()) }
    let totalListened = await server.totalListened
    var samples: [SimulationSample] = []
    for (index, book) in scenario.titles.enumerated() {
      var sample = SimulationSample(devices: states.map { $0[index] })
      if let row = await server.rows[book.id] {
        sample.server.rowID = row.id
        sample.server.position = row.currentTime
        sample.server.readingPosition = row.ebookProgress * book.duration
        sample.server.isFinished = row.isFinished
        sample.server.updatedAt = row.updatedAt
      }
      sample.server.totalListened = totalListened
      samples.append(sample)
    }
    return samples
  }

  /// Waits for the step to finish everywhere, then shows the rules what changed.
  @discardableResult
  func observe(
    resolved: (device: Int, books: [SimulatedBook])? = nil,
    heard: (device: SimulatedDevice, seconds: Double)? = nil
  ) async throws -> [SimulationSample] {
    for device in devices { await device.quiesce() }
    let deaths = try await relaunchTheDead()
    let samples = try await sample()
    let new = requests.value[seenRequests...]
    seenRequests += new.count
    result.trace += new.map { "    \($0.line)" }
    try await checkSoundness(new, samples: samples)
    for ledger in ledgers { try ledger.checkClosesOfOpenedSessions(new) }
    try checkPlayback(heard: heard, requests: new, samples: samples)
    try SimulatedListeningRules.check(
      total: await server.totalListened,
      reported: devices.reduce(watch?.reportedListening ?? 0) { $0 + $1.reportedListening })

    var moves = stockMoves
    stockMoves = []
    for device in devices {
      moves += device.moves
      device.moves = []
    }
    moves += watch?.moves ?? []
    watch?.moves = []
    link?.note(moves, at: clock.now())
    let deleted = await server.deletedRows
    let deletions = deleted[seenDeletions...].map { row in
      (row: row, by: new.first { $0.route == .progressDelete && $0.path.hasSuffix("/\(row.id)") }?.device)
    }
    seenDeletions = deleted.count
    let unchanged = await server.unchangedSaves
    let newlyUnchanged = unchanged[seenUnchangedSaves...]
    seenUnchangedSaves = unchanged.count
    for (index, book) in scenario.titles.enumerated() {
      let moves = moves.filter { $0.book == book }
      let deleted = deletions.filter { $0.row.itemID == book.id }.map {
        SimulatedDeletion(rowID: $0.row.id, by: $0.by, wasFinished: $0.row.isFinished)
      }
      let resolved = resolved?.books.contains(book) == true ? resolved?.device : nil
      let writers = new.filter { $0.route == .progressWrite && $0.path.hasSuffix("/\(book.id)") && $0.status == 200 }
      let rowTime = newlyUnchanged.last { $0.itemID == book.id }?.updatedAt
      let unchangedBy = rowTime.map { time in Dictionary(writers.map { ($0.device, time) }) { $1 } } ?? [:]
      try ledgers[index].record(
        moves: moves, deleted: deleted, unchangedBy: unchangedBy, after: samples[index], resolved: resolved)
      try aboutReading {
        try readingLedgers[index].record(
          moves: moves, deleted: deleted, unchangedBy: unchangedBy, pagesTaken: Self.pages(in: writers, of: book),
          after: samples[index], resolved: resolved)
      }
    }
    for death in deaths { recordKill(of: death.device, savedPosition: death.position) }
    // Two devices never act in the same millisecond, which is all the server's stamps can tell apart.
    clock.advance(by: 0.007)
    return samples
  }

  /// The last page of `book` each device sent in `writes`.
  private static func pages(in writes: [SimulatedRequest], of book: SimulatedBook) -> [Int: Double] {
    writes.reduce(into: [:]) { pages, write in
      let body = try? JSONSerialization.jsonObject(with: Data(write.body.utf8)) as? [String: Any]
      guard let fraction = body?["ebookProgress"] as? Double else { return }
      pages[write.device] = fraction * book.duration
    }
  }

  private func checkPlayback(
    heard: (device: SimulatedDevice, seconds: Double)?, requests: ArraySlice<SimulatedRequest>,
    samples: [SimulationSample]
  ) throws {
    for device in devices {
      for start in device.starts where try SimulatedPlaybackRules.check(start) {
        ledgers[device.book.number - 1].excuse(.playStartsWhereShown)
      }
      device.starts = []
      if device.player.isPlaying == false { playback.stopHearing(device.index) }
    }
    for start in watch?.starts ?? [] { _ = try SimulatedPlaybackRules.check(start) }
    watch?.starts = []
    playback.note(requests)
    guard let heard, heard.device.player.isPlaying else { return }
    let isExcused = try playback.hear(
      heard.seconds, on: heard.device.index, isOnline: heard.device.connection.isOnline,
      state: samples.map { $0.devices[heard.device.index] },
      sentAnything: requests.contains { $0.device == heard.device.index && $0.writesProgress && $0.reachedServer })
    if isExcused { ledgers[heard.device.book.number - 1].excuse(.playingKeepsSyncing) }
  }

  private func checkSoundness(_ requests: ArraySlice<SimulatedRequest>, samples: [SimulationSample]) async throws {
    if let request = await server.unsupported.first {
      throw SimulationFailure(rule: .simulatorIsSound, detail: "the fake server cannot answer \(request)")
    }
    let possible = Self.start...clock.now().addingTimeInterval(5 * 60)
    for request in requests {
      guard let stamp = request.stamps.first(where: { possible.contains($0) == false }) else { continue }
      throw SimulationFailure(
        rule: .simulatorIsSound,
        detail: "device \(request.device) sent the time \(stamp) at \(clock.now()): \(request.body)")
    }
    for index in devices.indices {
      guard
        let stamp = samples.map({ $0.devices[index] }).queued.compactMap(\.reachedAt).first(where: {
          possible.contains($0) == false
        })
      else { continue }
      throw SimulationFailure(
        rule: .simulatorIsSound, detail: "device \(index) queued the time \(stamp) at \(clock.now())")
    }
  }

  // MARK: - Settling

  private func settle() async throws {
    link?.settle()
    for device in devices {
      device.connection.clearFailures()
      if device.player.isPlaying { await device.pause() }
      await device.comeOnline()
      await device.stop()
      try await observe()
    }
    if let watch {
      watch.connection.clearFailures()
      try await close(watch)
      await watch.comeOnline()
      try await observe()
    }
    try await syncUntilQuiet()
    var listening = endedListening
    listening.committed += watch?.reportedListening ?? 0
    for device in devices {
      listening = listening + (try await SimulatedListeningLog.read(from: device.process.database))
    }
    try checkSettled(try await sample(), listening: listening)
  }

  private func checkSettled(_ samples: [SimulationSample], listening: SimulatedListeningLog) throws {
    for ledger in ledgers { try ledger.checkQueues() }
    let isWaiting = samples.contains { sample in
      sample.devices.queued.contains { $0.kind == "localSessionUpload" }
    }
    let exemptions = try SimulatedListeningRules.checkSettled(
      total: samples[0].server.totalListened, log: listening,
      isExcused: isWaiting || ledgers.contains(where: \.hasResolvedSinceAgreement))
    for _ in 0..<exemptions { ledgers[0].excuse(.neverLost) }
    for index in ledgers.indices {
      try ledgers[index].checkSettled()
      try aboutReading { try readingLedgers[index].checkSettled() }
    }
  }

  private func aboutReading(_ check: () throws -> Void) throws {
    do {
      try check()
    } catch var failure as SimulationFailure {
      failure.isReading = true
      throw failure
    }
  }

  private func syncUntilQuiet() async throws {
    var last = try await sample()
    for round in 0..<Self.maximumRounds {
      // Past the longest retry delay, so nothing waits only for time to pass. A refresh that failed
      // waits too, with nothing queued to show for it, so the first round always goes that far.
      let mayBeWaiting = round == 0 || last.contains { $0.devices.queued.isEmpty == false }
      clock.advance(by: mayBeWaiting ? 400 : 1)
      for device in devices {
        await device.pull()
        try await observe()
      }
      if let watch {
        await watch.open()
        try await observe()
      }
      let next = try await sample()
      if next == last { return }
      last = next
    }
    throw SimulationFailure(rule: .settles, detail: "still changing after \(Self.maximumRounds) rounds: \(last)")
  }

  /// SIM-R10: relaunching everyone after the final settle sends nothing and changes nothing.
  private func checkSettlingIsFinal() async throws {
    guard scenario.events.last == .settle else { return }
    result.trace.append("relaunch and settle again")
    let before = try await sample()
    let first = requests.value.count
    for device in devices { try await relaunch(device) }
    try await watch?.relaunch()
    try await syncUntilQuiet()
    if let write = requests.value[first...].first(where: \.writesProgress) {
      throw SimulationFailure(rule: .settlingIsFinal, detail: "a relaunch sent \(write.line)")
    }
    let after = try await sample()
    guard after == before else {
      throw SimulationFailure(rule: .settlingIsFinal, detail: "a relaunch changed \(before) to \(after)")
    }
  }
}

extension SimulatedRequest {
  var line: String {
    let answer = status.map(String.init) ?? "no answer"
    return "device \(device) \(method) \(path) \(body) -> \(answer)\(reachedServer ? "" : ", never arrived")"
  }

  /// The times a write claims, which the server may store.
  var stamps: [Date] {
    guard writesProgress else { return [] }
    return body.matches(of: /"(?:lastUpdate|updatedAt|startedAt)":(\d+)/).compactMap { match in
      Double(match.1).map { Date(timeIntervalSince1970: $0 / 1000) }
    }
  }
}
