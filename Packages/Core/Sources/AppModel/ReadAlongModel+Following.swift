import AdSkip
import Foundation
import ReaderCore

/// The following loop: plan a burst when the lead runs short, place each window as it lands, and
/// keep the spoken sentence highlighted and on screen.
@MainActor
extension ReadAlongModel {
  /// Page moves at most this often, and never while one is in flight (§4.4).
  static let moveInterval: Duration = .seconds(1)

  /// One playhead tick.
  func tick() async {
    guard isActive else { return }
    guard let source = playback.source(itemID: itemID),
      let playhead = playback.playhead(itemID: itemID)
    else {
      finish(.audioChanged)
      return
    }
    resyncIfSeekedAway(playhead)
    if burstTask == nil, status == .starting || playback.isPlaying(itemID: itemID),
      let burst = planner.nextBurst(
        playhead: playhead, rate: playback.rate(itemID: itemID), timeline: timeline,
        bookEnd: PickUpCoordinator.duration(of: source))
    {
      launch(burst, source: source)
    }
    await updateHighlight(at: playhead)
  }

  /// A playhead outside what is placed and what is being placed is a seek away, or a lead that
  /// ran dry: drop the burst in flight and start again with a single window there.
  private func resyncIfSeekedAway(_ playhead: Double) {
    guard timeline.coveredThrough(from: playhead) == nil else { return }
    if let span = burstSpan, playhead >= span.start, playhead < span.end { return }
    cancelBurst()
    planner.restart()
  }

  private func launch(_ burst: ReadAlongBurst, source: LookBackSource) {
    burstGeneration += 1
    let generation = burstGeneration
    burstSpan = burst.span
    let segments = LookBackPlan.segments(window: burst.span, tracks: source.tracks)
    let coordinator = self.coordinator
    burstTask = Task { [weak self] in
      do {
        let words = try await coordinator.transcribe(segments)
        await self?.land(burst, words: words, generation: generation)
      } catch is CancellationError {
      } catch is ReadAlongTooHot {
        self?.finishBurst(.tooHot, generation: generation)
      } catch {
        self?.finishBurst(.failed, generation: generation)
      }
      self?.clearBurst(generation)
    }
  }

  func cancelBurst() {
    burstTask?.cancel()
    burstTask = nil
    burstSpan = nil
    burstGeneration += 1
  }

  private func clearBurst(_ generation: Int) {
    guard generation == burstGeneration else { return }
    burstTask = nil
    burstSpan = nil
  }

  private func finishBurst(_ status: ReadAlongStatus, generation: Int) {
    guard generation == burstGeneration else { return }
    finish(status)
  }

  /// Places each window of a landed burst in turn. Three misses in a row end following.
  private func land(_ burst: ReadAlongBurst, words: [TranscriptWord], generation: Int) async {
    for window in burst.windows {
      let heard = ReadAlongBurst.words(words, in: window)
      let hint = timeline.predictedWord(at: window.start) ?? proportionalHint(window.start)
      let match = await ReadAlongPlacement.match(heard, in: text, hint: hint)
      guard generation == burstGeneration, Task.isCancelled == false else { return }
      timeline.record(window: window, match: match)
      if let match {
        hasMatched = true
        await loadSentences(around: match)
      }
      if planner.record(windowMatched: match != nil) {
        finish(hasMatched ? .lost : .notFound)
        return
      }
    }
    if status == .starting, hasMatched { status = .following }
    if let playhead = playback.playhead(itemID: itemID) { await updateHighlight(at: playhead) }
  }

  /// Where the window should be by its share of the book's duration, when nothing is placed yet.
  private func proportionalHint(_ time: Double) -> Int? {
    guard let source = playback.source(itemID: itemID) else { return nil }
    let duration = PickUpCoordinator.duration(of: source)
    guard duration > 0 else { return nil }
    return min(text.wordCount - 1, max(0, Int(time / duration * Double(text.wordCount))))
  }

  /// The sentences of the elements a match spans, and one either side (§4.3).
  private func loadSentences(around match: BookTextMatch) async {
    var ids = text.elementIDs(spanning: match.first...match.landing)
    for word in [match.first - 1, match.landing + 1] {
      if let id = text.location(ofWord: word)?.elementID { ids.append(id) }
    }
    for id in ids where sentences.contains(elementID: id) == false {
      await loadSentences(of: id)
    }
  }

  private func loadSentences(of elementID: String) async {
    let found = await renderer.sentences(inTextElement: elementID)
    sentences.add(elementID: elementID, sentences: found, in: text)
  }

  /// Highlights the spoken sentence, or nothing in a gap, and keeps it on screen while following.
  func updateHighlight(at playhead: Double) async {
    guard isActive else { return }
    var next: String?
    let word = timeline.word(at: playhead)
    if let word {
      if let element = text.location(ofWord: word)?.elementID,
        sentences.contains(elementID: element) == false
      {
        await loadSentences(of: element)
      }
      next = sentences.target(ofWord: word, in: text)
    }
    if next != target {
      target = next
      await renderer.highlightReadAlong(id: next)
    }
    await keepOnScreen(word: word)
  }

  /// Moves only when the target is off screen, at most once a second, never during a move. A
  /// target that runs on past the page turns it once the voice reaches the part not shown.
  private func keepOnScreen(word: Int?) async {
    guard status == .following, let target, isMoving == false else { return }
    if let runOn, runOn.target == target {
      await turnIfSpokenPast(runOn.shown, word: word)
      return
    }
    guard target != ensuredTarget else { return }
    let clock = ContinuousClock()
    if let lastMove, lastMove.duration(to: clock.now) < Self.moveInterval { return }
    ensuredTarget = target
    runOn = nil
    switch await renderer.readAlongTargetVisibility(id: target) {
    case .onScreen:
      return
    case .runsOn(let shown):
      runOn = (target, shown)
      await turnIfSpokenPast(shown, word: word)
    case .offScreen:
      isMoving = true
      lastMove = clock.now
      _ = await renderer.go(toReadAlongTarget: target)
      isMoving = false
    }
  }

  private func turnIfSpokenPast(_ shown: Double, word: Int?) async {
    guard let word, let progress = sentences.progress(ofWord: word, in: text), progress >= shown,
      isMoving == false
    else { return }
    runOn = nil
    isMoving = true
    lastMove = ContinuousClock().now
    _ = await renderer.turnReadAlongPage()
    isMoving = false
  }
}

/// Matching off the main actor: the alignment is the costly part of placing a window.
enum ReadAlongPlacement {
  static func match(
    _ words: [TranscriptWord], in text: BookText, hint: Int?
  ) async -> BookTextMatch? {
    guard words.isEmpty == false else { return nil }
    return BookTextMatcher.match(words, in: text, hint: hint)
  }
}
