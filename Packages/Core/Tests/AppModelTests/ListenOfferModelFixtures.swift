import AdSkip
import Foundation
import Persistence
import ReaderCore
import Synchronization
import TestSupport
import Testing

@testable import AppModel

/// Answers every subscription with one state, as the downloaded book's row would.
final class FixedReaderStateReading: ReaderStateReading, Sendable {
  let state: ReaderState

  init(_ state: ReaderState) {
    self.state = state
  }

  func observeReaderState(itemId: String) -> AsyncStream<ReaderState> {
    let state = state
    return AsyncStream { continuation in
      continuation.yield(state)
      continuation.finish()
    }
  }
}

/// The saved place and its anchor.
actor ListenOfferProgress: ReaderProgressAccessing {
  var restoreTarget: ReaderRestoreTarget?
  var anchor: ReadingAnchor?

  init(restoreTarget: ReaderRestoreTarget?, anchor: ReadingAnchor? = nil) {
    self.restoreTarget = restoreTarget
    self.anchor = anchor
  }

  func fetchRestoreTarget(itemID: String) async throws -> ReaderRestoreTarget? { restoreTarget }
  func write(position: ReadingPosition, ebookLocation: String?, itemID: String) async throws {}
  func markEbookAsFinished(itemID: String) async throws {}
  func requestSync() async {}
  func fetchAnchor(itemID: String) async throws -> ReadingAnchor? { anchor }
}

/// The book's text, scripted, recording what it was asked for.
final class FakeEPUBTextReading: EPUBTextReading, Sendable {
  struct Request: Equatable {
    let href: String?
    let place: EPUBTextPlace?
    let totalProgression: Double?
  }

  private let answer: Mutex<Result<EPUBTextContents, EPUBRenderingOpenFailure>>
  private let calls = Mutex<[Request]>([])

  init(_ answer: Result<EPUBTextContents, EPUBRenderingOpenFailure>) {
    self.answer = Mutex(answer)
  }

  var requests: [Request] { calls.withLock { $0 } }

  func textContents(
    localFileURL: URL, normalizing href: String?, place: EPUBTextPlace?,
    locating totalProgression: Double?
  ) async throws -> EPUBTextContents {
    calls.withLock {
      $0.append(Request(href: href, place: place, totalProgression: totalProgression))
    }
    return try answer.withLock { $0 }.get()
  }
}

/// Item detail's listen offer on the pick-up scenario's book, read as far as `saved`.
@MainActor
struct ListenOfferHarness {
  static let listenedAt = Date(timeIntervalSince1970: 1_000)
  static let readAt = Date(timeIntervalSince1970: 2_000)

  let model: ListenOfferModel
  let audio: FakePickUpAudio
  let text: FakeEPUBTextReading
  let gate: TranscriberGate
  let library: FakeLibraryReading

  init(
    scenario: PickUpScenario = PickUpScenario(),
    transcriber: any EpisodeTranscribing,
    saved: ReaderRestoreTarget? = .position(
      ReadingPosition(href: "chapter2.xhtml", progression: 0.5, totalProgression: 0.5)),
    anchor: ReadingAnchor? = nil,
    contents: Result<EPUBTextContents, EPUBRenderingOpenFailure>? = nil,
    recency: StoredFormatRecency? = StoredFormatRecency(
      lastListenedAt: ListenOfferHarness.listenedAt, lastReadAt: ListenOfferHarness.readAt,
      audioPosition: 600, durationSeconds: 2_400, ebookProgress: 0.5),
    asset: LookBackModel.AssetState = .installed,
    ebook: ReaderState = .downloadedReady(fileURL: URL(fileURLWithPath: "/tmp/book.epub")),
    offersPickUp: Bool = true
  ) {
    let gate = TranscriberGate()
    let audio = FakePickUpAudio(source: scenario.source)
    let text = FakeEPUBTextReading(
      contents
        ?? .success(
          EPUBTextContents(
            elements: scenario.book.elements, chapters: [], positionHref: "chapter2.xhtml",
            anchorElementID: nil)))
    let library = FakeLibraryReading()
    library.stubFormatRecency(recency, itemId: "book-1")
    let lookBack = LookBackModel.Dependencies(
      coordinator: LookBackCoordinator(
        dependencies: .init(
          gate: gate, transcriber: transcriber, yieldTranscripts: {}, resumeTranscripts: {},
          isTooHot: { false })),
      assetState: { asset },
      installAsset: {})
    model = ListenOfferModel(
      itemID: "book-1",
      dependencies: ListenOfferDependencies(
        lookBack: lookBack, audio: audio, library: library,
        readerState: FixedReaderStateReading(ebook),
        progress: ListenOfferProgress(restoreTarget: saved, anchor: anchor), text: text,
        preference: FixedPickUpOfferPreference(offersPickUp: offersPickUp)))
    self.audio = audio
    self.text = text
    self.gate = gate
    self.library = library
  }

  /// Accepts the offer and waits for the run to finish.
  func listen() async {
    model.listenFromPage()
    await model.task?.value
  }
}
