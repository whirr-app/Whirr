import Foundation
import ReaderCore

/// Read Along from the reader. It starts through pick-up's machinery, so
/// the speech model's install offer, the missing-recogniser state and Listen from here's probe are
/// shared; following itself is `ReadAlongModel`'s.
@MainActor
extension ReaderModel {
  /// Offered when the book has an audiobook, on the phone or not, the renderer can
  /// follow it and the app supplied the recogniser.
  public var canReadAlong: Bool {
    canListenFromHere && pickUpDependencies?.readAlong != nil && readAlongRenderer != nil
  }

  /// Starts following from the reader's menu. A book already playing is followed from its
  /// playhead; a paused or unloaded one is found at the page first and played from there, since
  /// the reader may have read well past where the audio stopped.
  public func startReadAlong() {
    startReadAlong(fromPage: true)
  }

  /// `fromPage` false is the player's Read Along, which follows the audio wherever it is.
  func startReadAlong(fromPage: Bool) {
    guard canReadAlong, readAlong?.isActive != true else { return }
    startWhenAudioReady(.readAlong(fromPage: fromPage))
  }

  /// Ends following for good and drops the model with the book text. Called from `close()`.
  func endReadAlong() {
    readAlong?.end()
    readAlong = nil
  }

  private var readAlongRenderer: (any ReadAlongRendering)? {
    renderer as? any ReadAlongRendering
  }

  func runReadAlong(
    fromPage: Bool, coordinator: PickUpCoordinator, audio: any ReaderPickUpAudio
  ) async throws {
    guard let dependencies = pickUpDependencies?.readAlong, let renderer = readAlongRenderer
    else { return }
    let playback = dependencies.playback
    let followsPlayhead =
      playback.source(itemID: itemID) != nil
      && (fromPage == false || playback.isPlaying(itemID: itemID))
    if followsPlayhead == false {
      pickUp = .finding(.listenFromHere)
      guard let time = try await audioTimeOfPage(coordinator: coordinator, audio: audio) else {
        return
      }
      audio.play(itemID: itemID, from: time)
    }
    let text = await bookText()
    try Task.checkCancellation()
    guard didClose == false else { return }
    guard text.wordCount > 0 else {
      pickUp = .notFound
      return
    }
    pickUp = nil
    let model =
      readAlong
      ?? ReadAlongModel(itemID: itemID, text: text, renderer: renderer, dependencies: dependencies)
    readAlong = model
    // The pages it turns to are the reader's from here.
    landsUntil = nil
    // The reader may have backgrounded while bookText() was still preparing the first run.
    if isInBackground {
      model.resumesInForeground = true
    } else {
      model.follow()
    }
  }
}
