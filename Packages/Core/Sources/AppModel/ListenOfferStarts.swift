import Foundation
import Observation

/// Play's listen offer outside item detail: the players, Home, a
/// collection, Up Next and the item menu all start a book through `play(itemID:start:)`, which
/// asks first when the policy says so. One ask at a time, one model at a time.
///
/// The host that shows the ask binds `offer` and answers through `jump()`, `resume()` and
/// `cancel()`. An answer is remembered for its book until the book's reading moves, so a pause
/// before the first listening tick is written does not ask again. Nothing is persisted.
@MainActor
@Observable
public final class ListenOfferStarts {
  /// The model whose ask, find or result a host should show; nil when none.
  public private(set) var offer: ListenOfferModel?

  @ObservationIgnored private let makeOffer: (String) -> ListenOfferModel
  /// The start the open ask holds back, run by Resume (and by the not-found alert's Resume).
  @ObservationIgnored private var held: Held?
  /// Each answered book's reading stamp at the time of the answer.
  @ObservationIgnored private var answeredReadAt: [String: Date?] = [:]
  /// The decision under way; internal so tests can await it.
  @ObservationIgnored private(set) var decision: Task<Void, Never>?

  /// A held start, and who wants to know how the ask ended: true when the book will play
  /// (Resume ran the start, or Jump is finding the page), false when nothing will.
  private struct Held {
    var start: @MainActor () async -> Bool
    var finish: ((Bool) -> Void)?
  }

  public init(makeOffer: @escaping (String) -> ListenOfferModel) {
    self.makeOffer = makeOffer
  }

  /// Starts `itemID` through `start`, asking first when the listen offer would. A call while a
  /// decision is under way is dropped; a call while the page is being found cancels the find and
  /// starts at once, so a second tap is always a way out that plays.
  public func play(itemID: String, start: @escaping @MainActor () async -> Void) {
    play(
      itemID: itemID,
      start: {
        await start()
        return true
      }, finish: nil)
  }

  /// As `play(itemID:start:)`, waiting for the answer: whether the book was started (by `start`,
  /// whose result this is, or by Jump). A call that is dropped reports false.
  public func playReporting(itemID: String, start: @escaping @MainActor () async -> Bool) async
    -> Bool
  {
    await withCheckedContinuation { continuation in
      play(itemID: itemID, start: start) { continuation.resume(returning: $0) }
    }
  }

  private func play(
    itemID: String, start: @escaping @MainActor () async -> Bool, finish: ((Bool) -> Void)?
  ) {
    guard decision == nil else {
      finish?(false)
      return
    }
    if let offer, offer.status == .finding {
      offer.cancel()
      end(started: false)
      decide { Self.report(await start(), to: finish) }
      return
    }
    let model = model(for: itemID)
    decide { [weak self] in
      guard let self, await self.asks(model) else {
        Self.report(await start(), to: finish)
        return
      }
      self.held = Held(start: start, finish: finish)
    }
  }

  /// Runs `body` as the one decision. A start is awaited inside it, so a tap while it is
  /// starting is dropped too.
  private func decide(_ body: @escaping @MainActor () async -> Void) {
    decision = Task { [weak self] in
      await body()
      self?.decision = nil
    }
  }

  /// Not `finish?(await start())`: optional chaining would skip the start when no one waits.
  private static func report(_ started: Bool, to finish: ((Bool) -> Void)?) {
    finish?(started)
  }

  /// Ends the held ask: reports `started` to whoever waits, and forgets the start.
  private func end(started: Bool) {
    held?.finish?(started)
    held = nil
  }

  /// Jump to Your Page.
  public func jump() {
    guard let offer else { return }
    remember(offer)
    // The book will play from the page; the start stays held for the not-found alert's Resume.
    held?.finish?(true)
    held?.finish = nil
    offer.listenFromPage()
  }

  /// Resume: runs the held start, from the ask or from the not-found alert.
  public func resume() {
    if let offer { remember(offer) }
    offer?.isOffering = false
    offer?.dismissStatus()
    guard let held else { return }
    self.held = nil
    decide { Self.report(await held.start(), to: held.finish) }
  }

  /// Cancel on the ask: nothing plays, and the book does not ask again until it is read.
  public func cancel() {
    if let offer {
      remember(offer)
      offer.isOffering = false
      offer.dismissStatus()
    }
    end(started: false)
  }

  /// The host that showed an unanswered ask went away: the tap did nothing.
  public func hostDismissed() {
    guard let offer, offer.isOffering else { return }
    offer.cancel()
    end(started: false)
  }

  /// The retained book changed (`PlaybackModel.nowPlayingIdentity`). An ask, find or result for
  /// another book is dropped; one for this book, such as a Jump that loaded it, is kept.
  public func nowPlayingChanged(itemID: String?) {
    guard let offer, offer.itemID != itemID else { return }
    offer.cancel()
    self.offer = nil
    end(started: false)
  }

  private func model(for itemID: String) -> ListenOfferModel {
    if let offer, offer.itemID == itemID { return offer }
    offer?.cancel()
    end(started: false)
    let model = makeOffer(itemID)
    offer = model
    return model
  }

  private func asks(_ model: ListenOfferModel) async -> Bool {
    if let answered = answeredReadAt[model.itemID], answered == readAt(model) { return false }
    // Every caller starts a book that is not playing here; finished comes from the row.
    return await model.offersOnPlay(isFinished: false, isPlaying: false)
  }

  private func remember(_ model: ListenOfferModel) {
    answeredReadAt[model.itemID] = readAt(model)
  }

  private func readAt(_ model: ListenOfferModel) -> Date? {
    model.dependencies.library.currentFormatRecency(itemId: model.itemID)?.lastReadAt
  }
}
