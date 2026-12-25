import Foundation
import ReaderCore

/// A pick-up action the reader runs.
enum ReaderPickUpAction: Equatable {
  case readFromHere(ReaderPickUpRequest)
  /// Go There on the offer: the request is taken only once the speech model is installed, so a
  /// declined install never pauses or replaces what is playing.
  case readFromOffer
  case listenFromHere
  /// Read Along: follows the playhead, first finding the page in the audio unless the book is
  /// already playing. From the player (`fromPage` false) it never looks at the page.
  case readAlong(fromPage: Bool)
  /// The player's Read from here when it had no request to hand over: the request is taken when
  /// the action runs, so a download wait never replays a stale playhead. Unlike the offer it
  /// moves the page even when the audio is behind it.
  case readFromPlayhead
}

/// Read from here and Listen from here. Both run on the shared recogniser through
/// `PickUpCoordinator`, report through `pickUp`, and stop when the reader closes, which cancels
/// the run and releases the recogniser. The book text and transcripts stay in memory and are never
/// logged (SECURITY.md rule 20).
@MainActor
extension ReaderModel {
  /// How long the matched passage stays highlighted after Read from here lands.
  static let pickUpHighlightSeconds: Double = 4

  /// Finds the audio's place in the book and moves the reader there, offering the way back.
  /// Runs only once the book is reading: a DRM-protected or failed open keeps its own
  /// state and is never covered by a pick-up status.
  public func readFromHere(_ request: ReaderPickUpRequest) {
    start(.readFromHere(request))
  }

  /// Finds the first word on screen in the audio and plays from there; `didStartListening`
  /// then tells the view to close the reader.
  public func listenFromHere() {
    guard canListenFromHere else { return }
    startWhenAudioReady(.listenFromHere)
  }

  /// Takes the pick-up offer: loads the book's audio paused, replacing anything playing,
  /// and runs Read from here, staying put if the audio is behind the page.
  public func goThere() {
    guard pickUp == .offered else { return }
    start(.readFromOffer)
  }

  /// Jump on item detail's read offer: Go There, asked before the open.
  func goToAudioOnOpen() {
    start(.readFromOffer)
  }

  /// The offer goes once the reader moves the page themselves.
  func withdrawPickUpOffer() {
    if pickUp == .offered {
      pickUp = nil
      pickUpOfferGap = nil
    }
    // A deliberate page move also ends a wait for the audiobook.
    endAudioWait()
  }

  /// The inputs opening offers on, from this phone's stamps as they stood before the open;
  /// nil when it does not offer. They carry the gap the banner names.
  func shouldOfferPickUpOnOpen() async -> ReaderPickUpOfferInputs? {
    guard mayOfferPickUp, let dependencies = pickUpDependencies,
      dependencies.offerPreference.offersPickUp,
      let inputs = await dependencies.audio.offerInputs(itemID: itemID),
      PickUpOfferPolicy.shouldOffer(inputs)
    else { return nil }
    return inputs
  }

  /// Installs the speech model the last action needed, then runs that action again.
  public func installPickUpAsset() {
    guard pickUp == .needsAsset, let dependencies = pickUpDependencies,
      let action = pendingPickUp
    else { return }
    pickUp = .installingAsset
    pickUpTask?.cancel()
    pickUpTask = Task { [weak self] in
      do {
        try await dependencies.lookBack.installAsset()
      } catch {
        self?.pickUp = .needsAsset
        return
      }
      guard let self, Task.isCancelled == false, self.didClose == false else { return }
      self.pickUp = nil
      self.start(action)
    }
  }

  /// Dismisses a finished status (not found, failed, the asset offer).
  public func dismissPickUp() {
    guard case .finding = pickUp else {
      cancelAudioWait()
      pickUp = nil
      pendingPickUp = nil
      return
    }
  }

  /// Offers Listen from here for any book with an audiobook, downloaded or not.
  func refreshListenFromHere() {
    canListenFromHere = pickUpDependencies != nil && category == .audiobook && didClose == false
  }

  /// Cancels a run and drops the book text. Called from `close()`.
  func endPickUp() {
    pickUpTask?.cancel()
    pickUpTask = nil
    pickUpHighlightTask?.cancel()
    pickUpHighlightTask = nil
    pickUpBookText = nil
    cancelAudioWait()
    pendingPickUp = nil
    pickUp = nil
    pickUpOfferGap = nil
  }

  func start(_ action: ReaderPickUpAction) {
    guard state == .reading, didClose == false, pickUpDependencies != nil else { return }
    if case .finding = pickUp { return }
    if pickUp == .installingAsset { return }
    pickUpTask?.cancel()
    pickUpTask = Task { [weak self] in
      await self?.run(action)
    }
  }

  func run(_ action: ReaderPickUpAction) async {
    guard let dependencies = pickUpDependencies else { return }
    switch await dependencies.lookBack.assetState() {
    case .unsupported:
      pickUp = .noRecogniser
      return
    case .downloadable:
      pendingPickUp = action
      pickUp = .needsAsset
      return
    case .installed:
      break
    }
    guard Task.isCancelled == false, didClose == false else { return }
    pendingPickUp = nil
    let coordinator = PickUpCoordinator(lookBack: dependencies.lookBack.coordinator)
    do {
      switch action {
      case .readFromHere(let request):
        pickUp = .finding(.readFromHere)
        try await runReadFromHere(request, coordinator: coordinator)
      case .readFromOffer, .readFromPlayhead:
        pickUp = .finding(.readFromHere)
        guard let request = await dependencies.audio.readFromHereRequest(itemID: itemID) else {
          try Task.checkCancellation()
          await recoverMissingAudio(for: action)
          return
        }
        try await runReadFromHere(
          request, coordinator: coordinator, staysIfBehind: action == .readFromOffer)
      case .listenFromHere:
        pickUp = .finding(.listenFromHere)
        try await runListenFromHere(coordinator: coordinator, audio: dependencies.audio)
      case .readAlong(let fromPage):
        try await runReadAlong(
          fromPage: fromPage, coordinator: coordinator, audio: dependencies.audio)
      }
    } catch is CancellationError {
      if didClose == false { pickUp = nil }
    } catch {
      if Task.isCancelled == false, didClose == false { pickUp = .failed }
    }
  }

  /// `staysIfBehind` keeps the page when the audio's place is before it: the offer is
  /// for reading on, and the page is already further.
  private func runReadFromHere(
    _ request: ReaderPickUpRequest, coordinator: PickUpCoordinator, staysIfBehind: Bool = false
  ) async throws {
    async let heard = coordinator.transcript(before: request.playhead, source: request.source)
    let text = await bookText()
    let words = try await heard
    let match = await PickUpCoordinator.match(
      words, in: text, playhead: request.playhead, source: request.source)
    try Task.checkCancellation()
    guard didClose == false else { return }
    guard let match, let landing = text.location(ofWord: match.landing) else {
      pickUp = .notFound
      return
    }
    if staysIfBehind, let onScreen = await firstWordOnScreen(in: text), match.landing < onScreen {
      pickUp = .alreadyPast
      return
    }
    let landed = await jump(to: nil) { try await $0.go(toTextElement: landing.elementID) }
    guard landed else {
      pickUp = .notFound
      return
    }
    pickUp = nil
    highlight(text.elementIDs(spanning: match.first...match.landing))
  }

  private func runListenFromHere(
    coordinator: PickUpCoordinator, audio: any ReaderPickUpAudio
  ) async throws {
    guard let time = try await audioTimeOfPage(coordinator: coordinator, audio: audio) else {
      return
    }
    audio.play(itemID: itemID, from: time)
    pickUp = nil
    didStartListening = true
  }

  /// Listen from here's probe: the book time of the first word on screen, loading the book paused
  /// when it is not the loaded one. Nil after setting the status that says why, or after a close.
  func audioTimeOfPage(
    coordinator: PickUpCoordinator, audio: any ReaderPickUpAudio
  ) async throws -> Double? {
    let text = await bookText()
    guard let target = await firstWordOnScreen(in: text) else {
      pickUp = .notFound
      return nil
    }
    guard let source = await audio.loadedSource(itemID: itemID) else {
      try Task.checkCancellation()
      pickUp = .failed
      return nil
    }
    let time = try await coordinator.listenFromHere(
      target: target, book: text, chapters: bookChapters(in: text), source: source)
    try Task.checkCancellation()
    guard didClose == false else { return nil }
    guard let time else {
      pickUp = .notFound
      return nil
    }
    return time
  }

  /// The publication's text, read through the renderer once per open and indexed off the main
  /// actor.
  func bookText() async -> BookText {
    if let pickUpBookText { return pickUpBookText }
    let elements = await renderer.textElements()
    let text = await PickUpCoordinator.bookText(elements)
    if didClose == false { pickUpBookText = text }
    return text
  }

  /// The book word Listen from here plays from: the first on screen, else the nearest to the
  /// current position when the renderer cannot say what is on screen.
  private func firstWordOnScreen(in text: BookText) async -> Int? {
    if let visible = await renderer.firstVisibleTextElement(),
      let word = text.wordOffset(of: visible)
    {
      return word
    }
    guard let position = currentPosition else { return nil }
    return text.firstWord(ofResource: position.href, progression: position.progression)
  }

  /// The contents entries that begin in the text, in book order, for the first guess's pairing.
  private func bookChapters(in text: BookText) -> [PickUpFirstGuess.BookChapter] {
    let chapters = (publication?.toc ?? []).compactMap { entry in
      entry.href.flatMap { text.firstWord(ofResource: $0) }.map {
        PickUpFirstGuess.BookChapter(title: entry.title, firstWord: $0)
      }
    }
    return chapters.sorted { $0.firstWord < $1.firstWord }
  }

  private func highlight(_ ids: [String]) {
    pickUpHighlightTask?.cancel()
    let renderer = self.renderer
    pickUpHighlightTask = Task {
      await renderer.highlightTextElements(ids: ids)
      try? await Task.sleep(for: .seconds(Self.pickUpHighlightSeconds))
      // Closing cancels this, and the renderer drops the group itself.
      guard Task.isCancelled == false else { return }
      await renderer.highlightTextElements(ids: [])
    }
  }
}
