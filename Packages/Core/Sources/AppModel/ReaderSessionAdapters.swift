import ReaderCore
import SyncEngine
import Synchronization

actor ReaderRestoreBox {
  private var target: ReaderRestoreTarget?
  func set(_ target: ReaderRestoreTarget?) { self.target = target }
  func position() -> ReadingPosition? {
    guard case .position(let position) = target else { return nil }
    return position
  }
}

struct ReaderRestoreProvider: ReadingRestoreTargetProviding {
  let box: ReaderRestoreBox
  func resolvedRestoreTarget() async -> ReadingPosition? { await box.position() }
}

struct ReaderIntentEmitter: ReadingSyncIntentEmitting {
  /// How long a position waits for its anchor: a background or close flush usually runs
  /// before the anchor for a just-turned page is taken. Past it the position goes without a CFI.
  static let anchorWait: Duration = .milliseconds(1_000)

  let itemID: String
  let progress: any ReaderProgressAccessing
  let renderer: any EPUBRendering
  var anchorWait: Duration = Self.anchorWait

  func emit(_ intent: ReadingSyncIntent) async throws {
    let renderer = renderer
    let position = intent.position
    let anchor = await BoundedWait.value(within: anchorWait) {
      await renderer.readingAnchor(for: position)
    }.flatMap { $0.position == position ? $0 : nil }
    // Only an anchor taken at this position names its block; otherwise no CFI, never an older one.
    try await progress.write(position: position, ebookLocation: anchor?.cfi, itemID: itemID)
    // After the position, so the row exists; a lost anchor only costs the listen offer its
    // exact start, so its failure never fails the position's write.
    if let anchor {
      try? await progress.write(anchor: anchor, itemID: itemID)
    }
  }
}

/// The first of an operation's result and nil once a limit passes. Unstructured on purpose: the
/// operation may await a task that ignores cancellation, which a task group would wait out.
enum BoundedWait {
  static func value<T: Sendable>(
    within limit: Duration, _ operation: @escaping @Sendable () async -> T?
  ) async -> T? {
    await withCheckedContinuation { continuation in
      let once = ResumeOnce(continuation)
      let timer = Task {
        do { try await Task.sleep(for: limit) } catch { return }
        once.resume(nil)
      }
      Task {
        let value = await operation()
        once.resume(value)
        timer.cancel()
      }
    }
  }

  private final class ResumeOnce<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T?, Never>?>
    init(_ continuation: CheckedContinuation<T?, Never>) {
      self.continuation = Mutex(continuation)
    }
    func resume(_ value: T?) {
      continuation.withLock { $0.take() }?.resume(returning: value)
    }
  }
}

final class ReaderFinishOfferer: ReadingFinishOffering {
  private let storedHandler = Mutex<(@Sendable () async -> Void)?>(nil)

  /// Set once, from `ReaderModel.init`: the model cannot hand a handler to its initialiser before
  /// it is fully formed. Reading under the lock keeps the detached offer from racing the write.
  var handler: (@Sendable () async -> Void)? {
    get { storedHandler.withLock { $0 } }
    set { storedHandler.withLock { $0 = newValue } }
  }

  func offerFinish() async {
    let handler = storedHandler.withLock { $0 }
    await handler?()
  }
}

actor ReaderCloseCoordinator {
  let tracker: ReadingSessionTracker
  let renderer: any EPUBRendering
  private var closed = false

  init(tracker: ReadingSessionTracker, renderer: any EPUBRendering) {
    self.tracker = tracker
    self.renderer = renderer
  }

  /// Ends the reading session and leaves the renderer alone. The renderer is shared, so a model
  /// that is going away without having been dismissed may only close its own session.
  func closeSession() async {
    await tracker.close()
  }

  func close() async {
    guard closed == false else { return }
    closed = true
    await closeSession()
    await renderer.close()
  }
}
