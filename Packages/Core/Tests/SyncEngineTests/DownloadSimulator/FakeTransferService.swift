import ABSApi
import Foundation
import SyncEngine
import TestSupport

/// The system's background transfer service. It outlives the app, and knows transfers by its own
/// numbers, so two for one download row are visible here though the app sees only the later.
final class FakeTransferService: Sendable {
  struct Transfer: Sendable, Equatable {
    let number: Int
    let identity: TransferIdentity
    let ino: String
    let destination: URL
    let token: String
    let allowsMobileData: Bool
    var isRunning = true
    /// What the server made of the token when the transfer last connected. Nil while it cannot move.
    var isAccepted: Bool?
  }

  enum Ending: Sendable, Equatable {
    case response(status: Int, body: Data)
    case failure(domain: String, code: Int)
  }

  /// Something the service has yet to tell the app.
  struct Callback: Sendable, Equatable {
    let transfer: Transfer
    let ending: Ending
    /// Cancelled because the listener swiped the app away, which is no failure.
    var wasSwipedAway = false
  }

  private struct State {
    var transfers: [Transfer] = []
    var callbacks: [Callback] = []
    var started = 0
    /// The last transfer started for each download, whether or not it is still here.
    var newest: [TransferIdentity: Int] = [:]
  }

  private let state = Locked(State())

  var transfers: [Transfer] { state.value.transfers }
  var callbacks: [Callback] { state.value.callbacks }

  func start(_ request: AuthorizedTransferRequest, destination: DownloadDestinationToken) -> Int {
    state.withValue { state in
      state.started += 1
      state.newest[destination.identity] = state.started
      let authorization = request.request.value(forHTTPHeaderField: "Authorization") ?? ""
      state.transfers.append(
        Transfer(
          number: state.started, identity: destination.identity, ino: request.fileID ?? "",
          destination: destination.destinationURL, token: String(authorization.dropFirst("Bearer ".count)),
          allowsMobileData: request.request.allowsCellularAccess))
      return state.started
    }
  }

  func isReplaced(_ transfer: Transfer) -> Bool { state.value.newest[transfer.identity] != transfer.number }

  func setRunning(_ isRunning: Bool, number: Int) {
    state.withValue { state in
      guard let index = state.transfers.firstIndex(where: { $0.number == number }) else { return }
      state.transfers[index].isRunning = isRunning
    }
  }

  /// Transfers that can move connect, and those that cannot lose their connection. A server looks at
  /// the token only when a request reaches it.
  func connect(canMove: (Transfer) -> Bool, accepts: (String) -> Bool) {
    state.withValue { state in
      for index in state.transfers.indices {
        let transfer = state.transfers[index]
        state.transfers[index].isAccepted =
          canMove(transfer) ? transfer.isAccepted ?? accepts(transfer.token) : nil
      }
    }
  }

  /// The ending is reported later, as a callback. A transfer that has already ended ignores this.
  func end(_ number: Int, _ ending: Ending, wasSwipedAway: Bool = false) {
    state.withValue { state in
      guard let index = state.transfers.firstIndex(where: { $0.number == number }) else { return }
      state.callbacks.append(
        Callback(transfer: state.transfers.remove(at: index), ending: ending, wasSwipedAway: wasSwipedAway))
    }
  }

  /// Ends a transfer and says nothing more about it, even if it had already finished.
  func retire(_ number: Int) {
    state.withValue { state in
      state.transfers.removeAll { $0.number == number }
      state.callbacks.removeAll { $0.transfer.number == number }
    }
  }

  /// What the system does when the app is swiped away.
  func forceQuit() {
    for transfer in transfers {
      end(transfer.number, .failure(domain: NSURLErrorDomain, code: NSURLErrorCancelled), wasSwipedAway: true)
    }
  }

  func nextCallback() -> Callback? {
    state.withValue { $0.callbacks.isEmpty ? nil : $0.callbacks.removeFirst() }
  }
}

/// One process's end of the transfer service. Copies `BackgroundDownloadSessionAdapter`, down to its
/// losing sight of a transfer another one replaced.
final class SimulatedTransferAdapter: BackgroundTransferring, Sendable {
  enum Fault: Sendable { case dropsCancels }

  private struct State {
    var known: [TransferIdentity: Int] = [:]
    var undelivered: Set<TransferIdentity> = []
    var events: [BackgroundTransferEvent] = []
  }

  private let service: FakeTransferService
  private let life: SimulatedLife
  private let fault: Fault?
  private let state = Locked(State())
  /// Unused: the runner hands over events itself, in an order the scenario chose.
  let events = AsyncStream<BackgroundTransferEvent> { $0.finish() }

  init(service: FakeTransferService, life: SimulatedLife, fault: Fault?) {
    self.service = service
    self.life = life
    self.fault = fault
    attach()
  }

  private func attach() {
    let transfers = service.transfers
    state.withValue { state in
      for transfer in transfers { state.known[transfer.identity] = transfer.number }
    }
  }

  func enqueue(_ request: AuthorizedTransferRequest, destination: DownloadDestinationToken) async {
    life.cross {
      let number = service.start(request, destination: destination)
      state.withValue { $0.known[destination.identity] = number }
    }
  }

  func pause(identity: TransferIdentity) async {
    life.cross { known(identity).map { service.setRunning(false, number: $0) } }
  }

  func resume(identity: TransferIdentity) async {
    life.cross { known(identity).map { service.setRunning(true, number: $0) } }
  }

  func cancel(identity: TransferIdentity) async {
    guard fault != .dropsCancels else { return }
    life.cross {
      known(identity).map {
        service.end($0, .failure(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
      }
    }
  }

  func retireIncompatibleTasks(allowCellular: Bool) async -> Set<TransferIdentity> {
    var retired: Set<TransferIdentity> = []
    life.cross {
      let ended = service.callbacks.map(\.transfer)
      for transfer in service.transfers + ended
      where transfer.allowsMobileData != allowCellular && known(transfer.identity) == transfer.number {
        service.retire(transfer.number)
        state.withValue { $0.known[transfer.identity] = nil }
        retired.insert(transfer.identity)
      }
    }
    return retired
  }

  func currentTasks() async -> [BackgroundTransferSnapshot] {
    guard life.isAlive else { return [] }
    attach()
    return state.value.known.sorted { $0.value < $1.value }.map { BackgroundTransferSnapshot(identity: $0.key) }
  }

  func undeliveredFinishes() async -> Set<TransferIdentity> { state.value.undelivered }

  func acknowledgeFinish(identity: TransferIdentity) async {
    life.cross { state.withValue { _ = $0.undelivered.remove(identity) } }
  }

  func known(_ identity: TransferIdentity) -> Int? { state.value.known[identity] }

  /// Events yielded to the app and not yet handled.
  var waiting: [BackgroundTransferEvent] { state.value.events }

  func nextEvent() -> BackgroundTransferEvent? {
    state.withValue { $0.events.isEmpty ? nil : $0.events.removeFirst() }
  }

  /// The delegate call. A finished file is in its place before the app hears of it.
  func receive(_ callback: FakeTransferService.Callback) throws {
    let identity = callback.transfer.identity
    let event: BackgroundTransferEvent
    var isFinish = false
    switch callback.ending {
    case .failure(let domain, let code):
      event = .failed(identity: identity, errorDomain: domain, errorCode: code)
    case .response(status: 401, _):
      event = .authChallenge(identity: identity)
    case .response(let status, let body):
      let destination = callback.transfer.destination
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      try body.write(to: destination)
      isFinish = true
      event = .finished(
        identity: identity, temporaryFileURL: destination,
        response: BackgroundTransferResponse(
          httpStatusCode: status, mimeType: status == 200 ? "audio/mpeg" : "text/plain",
          contentLength: Int64(body.count)))
    }
    state.withValue { state in
      state.known[identity] = nil
      if isFinish { state.undelivered.insert(identity) }
      state.events.append(event)
    }
  }
}

/// Whether one process is still running, and when it is due to die.
final class SimulatedLife: Sendable {
  private struct State {
    var isAlive = true
    var crossingsLeft: Int?
    var diesAfter = false
    var onDeath: (@Sendable () -> Void)?
  }

  private let state = Locked(State())

  var isAlive: Bool { state.value.isAlive }

  func onDeath(_ action: @escaping @Sendable () -> Void) { state.withValue { $0.onDeath = action } }

  /// Dies at the nth place from now where the app talks to something outside itself.
  func die(atCrossing crossing: Int, after: Bool) {
    state.withValue {
      $0.crossingsLeft = max(1, crossing)
      $0.diesAfter = after
    }
  }

  func end() {
    let action = state.withValue { state -> (@Sendable () -> Void)? in
      guard state.isAlive else { return nil }
      state.isAlive = false
      return state.onDeath
    }
    action?()
  }

  /// Does nothing for a dead process.
  func cross(_ action: () -> Void) {
    guard isAlive else { return }
    let death = state.withValue { state -> (isNow: Bool, after: Bool) in
      guard let left = state.crossingsLeft else { return (false, false) }
      state.crossingsLeft = left > 1 ? left - 1 : nil
      return (left == 1, state.diesAfter)
    }
    guard death.isNow else { return action() }
    if death.after { action() }
    end()
  }
}
