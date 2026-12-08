import Foundation
import Observation
import Persistence
import ReaderCore

/// What the listen offer needs: the recogniser, the book's audio,
/// this phone's recency, the downloaded ebook and its saved place, and the setting.
public struct ListenOfferDependencies {
  public var lookBack: LookBackModel.Dependencies
  public var audio: any ReaderPickUpAudio
  public var library: any LibraryReading
  public var readerState: any ReaderStateReading
  public var progress: any ReaderProgressAccessing
  public var text: any EPUBTextReading
  public var preference: any PickUpOfferPreference

  public init(
    lookBack: LookBackModel.Dependencies, audio: any ReaderPickUpAudio,
    library: any LibraryReading, readerState: any ReaderStateReading,
    progress: any ReaderProgressAccessing, text: any EPUBTextReading,
    preference: any PickUpOfferPreference
  ) {
    self.lookBack = lookBack
    self.audio = audio
    self.library = library
    self.readerState = readerState
    self.progress = progress
    self.text = text
    self.preference = preference
  }
}

public enum ListenOfferStatus: Sendable, Equatable {
  case finding
  /// The place was not found, or the audio or text could not be read.
  case notFound
  /// The place was found behind where the audio already is, so nothing played.
  /// The book stays loaded paused.
  case alreadyPast
}

/// Play, after reading: asks to start the audio where reading stopped, and runs Listen from here
/// against the saved place. Also asks on Read, after listening,
/// whether to open where the audio stopped. One per item detail, and
/// one at a time in `ListenOfferStarts` for every other Play; building
/// it does no work.
///
/// Nothing touches playback until the target is found in the text, so a protected or unreadable
/// book never replaces what is playing. The text lives only for one run and is never logged.
@MainActor
@Observable
public final class ListenOfferModel {
  public let itemID: String
  /// True while the dialog should be up.
  public var isOffering = false
  /// True while Read's dialog should be up.
  public var isOfferingRead = false
  /// How far reading is ahead of the audio while Play's dialog is up; nil when too small to name.
  public private(set) var listenOfferGap: Double?
  /// How far the audio is ahead of the page while Read's dialog is up.
  public internal(set) var readOfferGap: Double?
  public private(set) var status: ListenOfferStatus?

  @ObservationIgnored let dependencies: ListenOfferDependencies
  /// The progress row's audio position `offersOnPlay` decided on; the never-backwards guard's
  /// floor alongside the live playhead.
  @ObservationIgnored var decidedAudioPosition: Double?
  /// Where Resume Listening plays from after `.alreadyPast`.
  @ObservationIgnored private(set) var resumeTime: Double?
  /// The running Listen from here; internal so tests can await it.
  @ObservationIgnored private(set) var task: Task<Void, Never>?

  public init(itemID: String, dependencies: ListenOfferDependencies) {
    self.itemID = itemID
    self.dependencies = dependencies
  }

  /// Decides on a Play tap whether to ask first. False means play as today.
  public func offersOnPlay(isFinished: Bool, isPlaying: Bool) async -> Bool {
    guard status != .finding, dependencies.preference.offersPickUp,
      let recency = dependencies.library.currentFormatRecency(itemId: itemID)
    else { return false }
    let duration = recency.durationSeconds ?? 0
    decidedAudioPosition = recency.audioPosition
    // The page on the audio's scale where chapters match.
    let aligned = recency.alignedEbookPlace
    var inputs = ListenOfferInputs(
      lastListenedAt: recency.lastListenedAt, lastReadAt: recency.lastReadAt,
      audioFraction: duration > 0 ? recency.audioPosition / duration : nil,
      ebookFraction: aligned?.fraction ?? recency.ebookProgress,
      isAudioDownloaded: true, isEbookReady: true, isSpeechModelInstalled: true,
      isFinished: isFinished || recency.isFinished, isPlaying: isPlaying,
      isAligned: aligned?.isAligned ?? false, durationSeconds: recency.durationSeconds)
    // The stamps and fractions decide first, so a Play they refuse,
    // from any surface, waits for none of the reads below.
    var offers = ListenOfferPolicy.shouldOffer(inputs)
    if offers {
      inputs.isAudioDownloaded = await dependencies.audio.isAudioDownloaded(itemID: itemID)
      inputs.isEbookReady = await ebookFileURL() != nil
      inputs.isSpeechModelInstalled = await dependencies.lookBack.assetState() == .installed
      offers = ListenOfferPolicy.shouldOffer(inputs)
    }
    isOffering = offers
    listenOfferGap =
      offers
      ? FormatGap.seconds(
        ahead: inputs.ebookFraction, behind: inputs.audioFraction, duration: duration,
        rate: dependencies.audio.playbackRate(itemID: itemID)) : nil
    if offers { isOfferingRead = false }
    status = nil
    return offers
  }

  /// Jump to Your Page: listen from where reading stopped.
  public func listenFromPage() {
    isOffering = false
    guard status != .finding else { return }
    status = .finding
    task?.cancel()
    task = Task { [weak self] in
      await self?.run()
    }
  }

  public func dismissStatus() {
    if status == .notFound || status == .alreadyPast { status = nil }
  }

  /// Resume Listening on "already listened past": plays from where the audio already was.
  public func resumeListening() {
    guard status == .alreadyPast else { return }
    status = nil
    if let resumeTime { dependencies.audio.play(itemID: itemID, from: resumeTime) }
  }

  /// Leaving item detail, or the ask's owner moving on: the run stops and the recogniser is
  /// released. A load already under way
  /// finishes, leaving the book loaded paused.
  public func cancel() {
    task?.cancel()
    task = nil
    isOffering = false
    isOfferingRead = false
    listenOfferGap = nil
    readOfferGap = nil
    if status == .finding { status = nil }
  }

  private func run() async {
    do {
      guard let found = try await findTime() else {
        try Task.checkCancellation()
        status = .notFound
        return
      }
      try Task.checkCancellation()
      let playhead = await dependencies.audio.loadedPlayhead(itemID: itemID)
      try Task.checkCancellation()
      if let reference = Self.reference(playhead: playhead, decided: decidedAudioPosition),
        found.time < reference - Self.allowance(steppedBackWords: found.steppedBackWords)
      {
        resumeTime = reference
        status = .alreadyPast
        return
      }
      dependencies.audio.play(itemID: itemID, from: found.time)
      status = nil
    } catch is CancellationError {
      if status == .finding { status = nil }
    } catch {
      if Task.isCancelled == false { status = .notFound }
    }
  }

  /// The least a found place may be behind the audio and still play.
  static let minimumAllowanceSeconds: Double = 30

  /// Where the audio already is: the later of the loaded playhead, which may hold listening the
  /// row has not caught up with (a Watch start), and the row's position. Nil with neither.
  static func reference(playhead: Double?, decided: Double?) -> Double? {
    switch (playhead, decided) {
    case (let playhead?, let decided?): max(playhead, decided)
    case (let playhead?, nil): playhead
    case (nil, let decided?): decided
    case (nil, nil): nil
    }
  }

  /// How far behind the audio a found place may be: 30 seconds, or the stepped-back element read
  /// at the fallback rate when that is longer, so the deliberate step back never trips the guard.
  static func allowance(steppedBackWords: Int) -> Double {
    max(
      minimumAllowanceSeconds, Double(steppedBackWords) / ListenFromHereSearch.fallbackRate)
  }

  /// A found place: its book time, and how many words the target stepped back over.
  struct FoundPlace: Equatable {
    var time: Double
    var steppedBackWords: Int
  }

  /// The book time the saved place is spoken at; nil when it cannot be found.
  private func findTime() async throws -> FoundPlace? {
    guard let fileURL = await ebookFileURL() else { return nil }
    let position = try await savedPosition()
    let anchor = try await dependencies.progress.fetchAnchor(itemID: itemID)
    let contents = try await dependencies.text.textContents(
      localFileURL: fileURL, normalizing: position.href,
      place: Self.place(anchor: anchor, position: position),
      locating: position.totalProgression)
    try Task.checkCancellation()
    let book = await PickUpCoordinator.bookText(contents.elements)
    guard let target = Self.target(in: book, contents: contents, position: position) else {
      return nil
    }
    let chapters = contents.chapters.compactMap { chapter in
      book.firstWord(ofResource: chapter.href).map {
        PickUpFirstGuess.BookChapter(title: chapter.title, firstWord: $0)
      }
    }.sorted { $0.firstWord < $1.firstWord }
    // Only now, with a target in the text, is the audio loaded, replacing what was loaded.
    guard let source = await dependencies.audio.loadedSource(itemID: itemID) else { return nil }
    try Task.checkCancellation()
    let coordinator = PickUpCoordinator(lookBack: dependencies.lookBack.coordinator)
    let time = try await coordinator.listenFromHere(
      target: target, book: book, chapters: chapters, source: source)
    return time.map {
      FoundPlace(time: $0, steppedBackWords: book.wordCount(ofElementHolding: target))
    }
  }

  /// The saved place: the anchor's block when it resolved (exact), else the saved position within
  /// its resource stepped back one element, else total progression located in its resource, else
  /// its plain share of the book's words (approximate, §4.3 step 3).
  static func target(
    in book: BookText, contents: EPUBTextContents, position: SavedPlace
  ) -> Int? {
    guard book.wordCount > 0 else { return nil }
    if let id = contents.anchorElementID,
      let word = book.wordOffset(of: BookTextLocation(elementID: id, wordOffset: 0))
    {
      return word
    }
    if let href = contents.positionHref, let progression = position.progression,
      let word = book.firstWord(ofResource: href, progression: progression)
    {
      return book.firstWord(ofElementBefore: word)
    }
    if let located = contents.located,
      let word = book.firstWord(ofResource: located.href, progression: located.progression)
    {
      return book.firstWord(ofElementBefore: word)
    }
    guard let total = position.totalProgression else { return nil }
    let word = Int(min(max(total, 0), 1) * Double(book.wordCount - 1))
    return book.firstWord(ofElementBefore: word)
  }

  struct SavedPlace: Equatable {
    var saved: ReadingPosition?
    var href: String? { saved?.href }
    var progression: Double? { saved?.progression }
    var totalProgression: Double?
    /// Another client's CFI, when the row has no position of this device's.
    var serverLocation: String?
  }

  /// The anchor only when it was taken at the saved position; a server row's CFI otherwise.
  static func place(anchor: ReadingAnchor?, position: SavedPlace) -> EPUBTextPlace? {
    if let anchor, position.saved != nil, anchor.position == position.saved {
      return .anchor(anchor)
    }
    return position.serverLocation.map(EPUBTextPlace.serverLocation)
  }

  private func savedPosition() async throws -> SavedPlace {
    switch try await dependencies.progress.fetchRestoreTarget(itemID: itemID) {
    case .position(let position):
      SavedPlace(saved: position, totalProgression: position.totalProgression)
    case .totalProgression(let total):
      SavedPlace(saved: nil, totalProgression: total)
    case .serverLocation(let cfi, let total):
      SavedPlace(saved: nil, totalProgression: total, serverLocation: cfi)
    case nil:
      SavedPlace(saved: nil, totalProgression: nil)
    }
  }

  private func ebookFileURL() async -> URL? {
    for await state in dependencies.readerState.observeReaderState(itemId: itemID) {
      if case .downloadedReady(let fileURL) = state { return fileURL }
      return nil
    }
    return nil
  }
}
