import Foundation
import GRDB
import Persistence
import TestSupport

@testable import SyncEngine

/// What one run produced. Two runs of a scenario must be equal, traces included.
struct DownloadSimulationResult: Sendable, Equatable {
  var failure: DownloadFailure?
  var exemptions: [String: Int] = [:]
  /// How often each thing worth reaching was reached, to show the histories are not all idle.
  var counts: [String: Int] = [:]
  var trace: [String] = []

  var report: String {
    let outcome = failure.map { "\($0.rule.rawValue): \($0.detail)" } ?? "passed"
    return ([outcome] + trace).joined(separator: "\n")
  }
}

/// Plays a history against the real download code and checks the rules after every step.
///
/// One clock moves only here, and each step is waited out before the next. Nothing reads a random
/// number after the scenario is made.
final class DownloadSimulation {
  /// Far from the real date, so anything that reads the system clock is caught.
  private static let start = Date(timeIntervalSince1970: 1_750_000_000)
  private static let maximumRounds = 24

  private let scenario: DownloadScenario
  private let fault: SimulatedTransferAdapter.Fault?
  private let scope: OnDiskDatabaseScope
  private let clock = FakeSyncClock(now: start)
  private let phone: SimulatedPhone
  private var app: SimulatedDownloadApp?
  private var ledger = DownloadLedger()
  private var result = DownloadSimulationResult()
  private var accountID: Int64 = 0
  private var isHolding = false
  private var lastLines: [String] = []
  /// Suspended transfers a relaunch started another beside, by number. Plan §6 has why that is let be.
  private var leftBehind: Set<Int> = []

  private init(_ scenario: DownloadScenario, fault: SimulatedTransferAdapter.Fault?, scope: OnDiskDatabaseScope) throws
  {
    self.scenario = scenario
    self.fault = fault
    self.scope = scope
    phone = try SimulatedPhone(
      clock: clock, databaseURL: scope.url("phone.sqlite"), filesURL: scope.url("downloads"))
  }

  /// `fault` plants a known bug.
  static func run(
    _ scenario: DownloadScenario, fault: SimulatedTransferAdapter.Fault? = nil
  ) async throws -> DownloadSimulationResult {
    try await withOnDiskDatabases(named: "download-simulation") { scope in
      let simulation = try DownloadSimulation(scenario, fault: fault, scope: scope)
      let database = try scope.open(at: simulation.phone.databaseURL)
      simulation.accountID = try await simulation.phone.seed(database)
      scope.close(database)
      do {
        try await simulation.launch(handled: 0, first: nil)
        for event in scenario.events { try await simulation.step(event) }
      } catch let failure as DownloadFailure {
        simulation.result.failure = failure
      }
      simulation.end()
      simulation.result.exemptions = simulation.ledger.exemptions
      return simulation.result
    }
  }

  private func count(_ name: String) { result.counts[name, default: 0] += 1 }

  // MARK: - Steps

  private func step(_ event: DownloadEvent) async throws {
    result.trace.append("\(event)")
    clock.advance(by: 1)
    try await apply(event)
    phone.connectTransfers()
    try await deliver()
    try await observe()
  }

  private func apply(_ event: DownloadEvent) async throws {
    switch event {
    case .act(let act): try await running().perform(act)
    case .during(let route, let act): try await interrupt(route, with: act)
    case .transfer(let index, let outcome): move(index, outcome)
    case .holdCallbacks: isHolding = true
    case .deliver: isHolding = false
    case .dieAt(let crossing, let after): app?.life.die(atCrossing: crossing, after: after)
    case .quit: end()
    case .forceQuit:
      end()
      phone.service.forceQuit()
    case .launch(let handled, let first):
      if app == nil { try await launch(handled: handled, first: first) }
    case .foreground:
      try await app?.refreshHome()
      await app?.runAutomation()
      await app?.refreshShow()
    case .downloadUpNext(let policy): await phone.preferences.setQueueAutoDownloadPolicy(policy)
    case .downloadSaved(let policy): await phone.preferences.setSavedShelfAutoDownloadPolicy(policy)
    case .downloadNewEpisodes(let keep):
      try await running().downloadNewEpisodes(keep: keep)
      ledger.downloadNewEpisodes(keep: keep)
    case .deletePlayed(let everything, let automatic):
      await phone.preferences.setDeleteWhenFinished(everything)
      try await running().deletePlayedAutomatic(automatic)
      ledger.deletePlayedAutomatic(automatic)
    case .publish(let target): try await publish(target)
    case .join(let target): try await change(target, isMember: true)
    case .leave(let target): try await change(target, isMember: false)
    case .smartList(let isOn):
      ledger.smartList(isOn)
      try await running().smartList(isOn)
    case .listen(let target):
      guard target.episodeID == nil, ledger.isFinished(target) == false else { return }
      ledger.listen(to: target)
      try await running().listen(to: target)
    case .network(let network): await change(to: network)
    case .allowMobileData(let isAllowed):
      await phone.preferences.setAllowCellular(isAllowed)
      await app?.mobileDataSettingChanged()
    case .lowPower(let isLow):
      phone.network.isLowPowerMode = isLow
      await app?.networkChanged()
    case .lowSpace(let isLow): phone.space.availableCapacityBytesValue = isLow ? 0 : .max
    case .serverIsUp(let isUp): phone.server.isUp = isUp
    case .expireToken:
      // A token lasts an hour, so two cannot expire within moments of each other.
      clock.advance(by: 60 * 60)
      phone.server.expireToken()
    case .endSession: phone.server.endSession()
    case .signIn: try await running().signIn()
    case .wait(let minutes): clock.advance(by: Double(minutes) * 60)
    case .settle: try await settle()
    }
  }

  private func publish(_ target: SimulatedDownload) async throws {
    guard target.episodeID != nil, ledger.canPublish(target) else { return }
    let app = try await running()
    try await app.publish(target)
    ledger.publish(target)
    await app.refreshShow()
  }

  private func change(_ target: SimulatedDownload, isMember: Bool) async throws {
    let app = try await running()
    ledger.setMember(target, isMember)
    try await app.refreshPlaylist(ledger.members)
    if isMember == false, app.life.isAlive { ledger.forgetDecline(target) }
  }

  /// A tap on something starts the app if it is not running.
  private func running() async throws -> SimulatedDownloadApp {
    if app == nil { try await launch(handled: .max, first: nil) }
    return app!
  }

  private func interrupt(_ route: SimulatedDownloadServer.Route, with act: DownloadAct) async throws {
    // Asking for a book needs tokens, and would wait for the refresh, which here waits for it.
    // Nobody reaches Storage while a request is on its way.
    if act == .removeAll { return }
    if route == .refresh, act.mayAskForABook { return }
    let app = try await running()
    app.link.interrupt(route) { [weak app] in await app?.perform(act) }
  }

  private func change(to network: DownloadEvent.Network) async {
    let wasMetered = phone.network.isMetered
    phone.isOnline.value = network != .offline
    if network != .offline { phone.network.isConstrainedOrCellular = network == .mobile }
    await app?.networkChanged()
    if wasMetered, phone.network.isMetered == false { await app?.runAutomation() }
  }

  // MARK: - Transfers

  private func move(_ index: Int, _ outcome: DownloadEvent.Outcome) {
    phone.connectTransfers()
    let movable = phone.service.transfers.filter(phone.canMove)
    guard movable.isEmpty == false else { return }
    finish(movable[index % movable.count], outcome)
  }

  private func finish(_ transfer: FakeTransferService.Transfer, _ outcome: DownloadEvent.Outcome) {
    let contents = SimulatedDownload.file(ino: transfer.ino)?.contents ?? Data()
    count("transfer \(outcome)")
    let ending: FakeTransferService.Ending =
      switch outcome {
      case .failsWith(let code): .failure(domain: NSURLErrorDomain, code: code)
      case _ where transfer.isAccepted == false: .response(status: 401, body: Data())
      case .finishes: .response(status: 200, body: contents)
      case .answers(let status): .response(status: status, body: Data("sorry".utf8))
      case .isCutShort: .response(status: 200, body: contents.dropLast())
      }
    phone.service.end(transfer.number, ending)
  }

  /// The system's half of delivery: files move into place and events wait for the coordinator.
  private func receiveCallbacks() throws {
    guard let app, app.life.isAlive else { return }
    while let callback = phone.service.nextCallback() {
      noteFailure(callback)
      try app.adapter.receive(callback)
    }
  }

  private func noteFailure(_ callback: FakeTransferService.Callback) {
    guard callback.wasSwipedAway == false, let target = SimulatedDownload.owning(ino: callback.transfer.ino)
    else { return }
    let size = SimulatedDownload.file(ino: callback.transfer.ino)?.size
    if case .response(status: 200, let body) = callback.ending, body.count == size { return }
    ledger.noteFailure(of: target)
  }

  private func deliver() async throws {
    guard isHolding == false else { return }
    try receiveCallbacks()
    // Handling one can lead to another, such as a cancellation.
    while await app?.handleNextEvent() == true { try receiveCallbacks() }
  }

  // MARK: - Process lifetime

  private func launch(handled: Int, first: DownloadAct?) async throws {
    let database = try scope.open(at: phone.databaseURL)
    let app = try SimulatedDownloadApp(phone: phone, database: database, accountID: accountID, fault: fault)
    self.app = app
    count("launch")
    isHolding = false
    try receiveCallbacks()
    // How a transfer failed in the last run is always handled first. Plan §5 has what happens if it is not.
    let lastFailure = app.adapter.waiting.lastIndex(where: \.isFailure).map { $0 + 1 } ?? 0
    for _ in 0..<max(lastFailure, min(handled, app.adapter.waiting.count)) { _ = await app.handleNextEvent() }
    // Plan §6 has what Resume does here. Nobody can reach the button in time.
    if let first, first.isResume == false { await app.perform(first) }
    await app.coordinator.reconcileAfterLaunch()
    await app.runAutomation()
    try await deliver()
  }

  private func end() {
    guard let app else { return }
    app.life.end()
    collectDeeds()
    scope.close(app.database)
    self.app = nil
  }

  private func collectDeeds() {
    for deed in app?.takeDeeds() ?? [] {
      if deed.result != .done { result.trace.append("    \(deed.act): \(deed.result)") }
      count("\(deed.act)".prefix { $0 != "(" } + (deed.result == .done ? "" : " refused"))
      ledger.note(deed)
    }
  }

  // MARK: - Looking

  private func observe() async throws {
    if let app, app.life.isAlive == false {
      result.trace.append("    the app died")
      count("death")
      end()
    }
    phone.connectTransfers()
    guard let app else { return }
    collectDeeds()
    let sample = try await sample(app)
    if sample.lines != lastLines {
      result.trace += sample.lines.map { "    \($0)" }
      lastLines = sample.lines
    }
    try ledger.check(sample)
    try checkTransfers(sample, app)
    // Past the longest wait between refreshes, whose length is random.
    if app.link.refreshFailed.value {
      app.link.refreshFailed.value = false
      clock.advance(by: 301)
    }
  }

  private func sample(_ app: SimulatedDownloadApp) async throws -> DownloadSample {
    var sample = DownloadSample()
    sample.rows = try await app.downloads.fetchAllAsync().map { row in
      guard let id = row.id, let target = SimulatedDownload.owning(ino: row.serverFileIno) else {
        throw DownloadFailure(rule: .simulatorIsSound, detail: "an unknown row \(row.serverFileIno)")
      }
      return DownloadSample.Row(
        id: id, target: target, ino: row.serverFileIno, state: row.state,
        isAutomatic: row.origin == .automatic, source: row.requestSource,
        willRetry: row.autoRetryNotBefore != nil, path: row.destinationRelativePath)
    }.sorted { $0.id < $1.id }
    let reading = DefaultDownloadReading(database: app.database)
    for book in SimulatedDownload.books {
      sample.books[book] = await reading.currentItemDownloadStatusAsync(itemId: book.itemID)
    }
    sample.transfers = phone.service.transfers
    let queued = await app.queue.fetchQueue().map(\.identity)
    for target in SimulatedDownload.allCases where queued.contains(target.identity) {
      sample.queued[target] = try await app.queue.isDownloadDeclined(target.identity)
    }
    sample.upNextIsOn = phone.preferences.queueAutoDownloadPolicy != .never
    sample.isPinned = await app.pins.pinnedKeys(accountID: accountID).isEmpty == false
    sample.deletesEverythingPlayed = phone.preferences.deleteWhenFinished
    sample.files = try Self.files(under: phone.filesURL)
    return sample
  }

  private static func files(under root: URL) throws -> [String: Data] {
    var files: [String: Data] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
      let url = root.appendingPathComponent(path)
      if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
        files[path] = try Data(contentsOf: url)
      }
    }
    return files
  }

  /// DLS-R5 and DLS-R8 for a running app.
  private func checkTransfers(_ sample: DownloadSample, _ app: SimulatedDownloadApp) throws {
    let reported = Set(phone.service.callbacks.map(\.transfer.identity) + app.adapter.waiting.map(\.identity))
    let transfers = withoutLeftBehind(sample.transfers)
    for row in sample.rows where row.state == .downloading {
      let live = transfers.filter { $0.identity == .abs(rowID: row.id) }
      guard live.count == 1 ? live[0].isRunning : (live.isEmpty && reported.contains(.abs(rowID: row.id))) else {
        throw DownloadFailure(rule: .nothingIsLeftOver, detail: "\(row.line) has transfers \(live.map(\.number))")
      }
    }
    for transfer in transfers {
      let row = sample.rows.first { .abs(rowID: $0.id) == transfer.identity }
      guard let row, transfer.isRunning == (row.state == .downloading),
        app.adapter.known(transfer.identity) == transfer.number
      else {
        throw DownloadFailure(
          rule: .nothingIsLeftOver,
          detail: "transfer \(transfer.number) for \(transfer.identity) belongs to \(row?.line ?? "no row")")
      }
    }
    let running = sample.transfers.filter(\.isRunning)
    if phone.network.isMetered, phone.preferences.allowCellular == false,
      let spending = running.first(where: \.allowsMobileData)
    {
      throw DownloadFailure(rule: .mobileDataOffMeansOff, detail: "transfer \(spending.number) may use mobile data")
    }
  }

  /// Only one that stays suspended is let be. Were it to run, it would count again.
  private func withoutLeftBehind(_ transfers: [FakeTransferService.Transfer]) -> [FakeTransferService.Transfer] {
    if result.counts["launch", default: 0] > 1 {
      for old in transfers where old.isRunning == false && leftBehind.contains(old.number) == false {
        guard phone.service.isReplaced(old) else { continue }
        leftBehind.insert(old.number)
        count("left behind")
      }
    }
    return transfers.filter { $0.isRunning || leftBehind.contains($0.number) == false }
  }

  // MARK: - Settling

  private func settle() async throws {
    isHolding = false
    phone.isOnline.value = true
    phone.network.isConstrainedOrCellular = false
    phone.network.isLowPowerMode = false
    phone.space.availableCapacityBytesValue = .max
    phone.server.isUp = true
    var app = try await running()
    app.life.die(atCrossing: .max, after: false)
    try await observe()
    if phone.server.hasSession == false || lastLines.contains(where: { $0.contains("pausedAuth") }) {
      try await app.signIn()
    }
    try await runUntilQuiet()
    var sample = try await self.sample(app)
    try ledger.checkSettled(sample)

    let failed = ledger.failedTargets(in: sample)
    if failed.isEmpty == false {
      for target in failed { await app.perform(.resume(target)) }
      try await runUntilQuiet()
      sample = try await self.sample(app)
      try ledger.checkSettled(sample)
      if let target = ledger.failedTargets(in: sample).first {
        throw DownloadFailure(rule: .nothingSticks, detail: "Try Again did not download \(target)")
      }
    }

    end()
    app = try await running()
    try await runUntilQuiet()
    var relaunched = try await self.sample(app)
    try DownloadLedger.checkNoLeftovers(relaunched)
    sample.files = relaunched.files
    // A launch retires a paused transfer made under the other mobile-data setting. Resume starts another.
    sample.transfers = []
    relaunched.transfers = []
    guard relaunched == sample else {
      throw DownloadFailure(
        rule: .settlingIsFinal, detail: "a relaunch changed \(sample.lines) to \(relaunched.lines)")
    }
  }

  private func runUntilQuiet() async throws {
    guard let app else { return }
    var last: [String]?
    for _ in 0..<Self.maximumRounds {
      await app.networkChanged()
      try await app.refreshHome()
      await app.runAutomation()
      await app.refreshShow()
      try await deliver()
      phone.connectTransfers()
      while let transfer = phone.service.transfers.first(where: phone.canMove) {
        finish(transfer, .finishes)
        try await deliver()
        try await observe()
      }
      try await observe()
      if last == lastLines { return }
      last = lastLines
      // Past the longest retry delay.
      clock.advance(by: 2.1 * 60 * 60)
    }
    throw DownloadFailure(rule: .nothingSticks, detail: "still changing after \(Self.maximumRounds) rounds")
  }
}

extension BackgroundTransferEvent {
  var identity: TransferIdentity {
    switch self {
    case .progress(let identity, _, _), .finished(let identity, _, _), .failed(let identity, _, _),
      .authChallenge(let identity):
      identity
    }
  }

  fileprivate var isFailure: Bool {
    switch self {
    case .failed, .authChallenge: true
    case .finished, .progress: false
    }
  }
}
