import AppModel
import Foundation
import Observation

/// The page's sleep rewind sheet: its model, prefetched when the offer's banner appears for a
/// loaded book (a streamed one only on an unmetered link), and kept until the offer has ended
/// and the sheet is closed.
/// Shaped like `PlayerLookBackController`.
@MainActor
@Observable
final class SleptThroughController {
  private(set) var model: LookBackModel?
  /// The window the model was built for: a snapshot taken from the offer, so it outlives it.
  private(set) var window: SleptThroughWindow?
  var isPresented = false

  private let makeDependencies: @MainActor () -> LookBackModel.Dependencies
  /// Set by the first tapped sentence, before the accept it starts has run, so a second quick tap
  /// plays on the plain path rather than finding the offer still there.
  private var hasAccepted = false

  init(
    makeDependencies: @escaping @MainActor () -> LookBackModel.Dependencies = {
      LookBackComposition.dependencies()
    }
  ) {
    self.makeDependencies = makeDependencies
  }

  /// The banner appeared: transcribe the opening window now, so the text is usually there by the
  /// tap. Does not pause or seek: an offer exists only while the book is paused near the window's
  /// end. A book with neither files nor a stream starts nothing.
  func start(window: SleptThroughWindow, playback: PlaybackModel, offerModel: SleepRewindOfferModel)
    async
  {
    guard model == nil || self.window != window else { return }
    guard let source = playback.lookBackSource(for: window.itemID) else { return }
    let model = makeModel(window: window, source: source, playback: playback, offerModel: offerModel)
    self.model = model
    self.window = window
    await model.prefetch()
  }

  /// The banner's Look Back: raises the sheet on the prefetched model, or, for a restored book, loads it
  /// paused and builds one. A failed load raises nothing; the player shows why.
  func show(playback: PlaybackModel, offerModel: SleepRewindOfferModel) async {
    if model == nil {
      guard let window = offerModel.sleptThroughWindow else { return }
      guard await playback.loadForLookBack(itemID: window.itemID) else { return }
      // A true load does not mean audio to read: the sheet then says why it cannot.
      let source = playback.lookBackSource(for: window.itemID)
      model = makeModel(window: window, source: source, playback: playback, offerModel: offerModel)
      self.window = window
    }
    offerModel.sleptThroughSheetItemID = window?.itemID
    isPresented = true
  }

  /// The sheet closed: release the Look Back tip, and drop the text once the offer is gone too.
  func sheetClosed(offerModel: SleepRewindOfferModel?) {
    isPresented = false
    if let offerModel, offerModel.sleptThroughSheetItemID == window?.itemID {
      offerModel.sleptThroughSheetItemID = nil
    }
    offerEnded(offerModel: offerModel)
  }

  /// The offer may have ended: drop the text unless the sheet is still being read.
  func offerEnded(offerModel: SleepRewindOfferModel?) {
    guard isPresented == false, let window else { return }
    guard offerModel?.offer?.itemID != window.itemID else { return }
    discard()
  }

  /// The player closed or the app left the foreground before the sheet was shown: stop the
  /// prefetch, which releases the recogniser. What landed is kept for the tap.
  func cancelPrefetch() {
    guard isPresented == false else { return }
    model?.cancelPrefetch()
  }

  /// The page moved to another item: the text no longer answers for anything.
  func discard() {
    isPresented = false
    model?.cancelPrefetch()
    model = nil
    window = nil
    hasAccepted = false
  }

  private func makeModel(
    window: SleptThroughWindow, source: LookBackSource?, playback: PlaybackModel,
    offerModel: SleepRewindOfferModel
  ) -> LookBackModel {
    hasAccepted = false
    return LookBackModel(
      source: source, playhead: window.end, dependencies: makeDependencies(),
      initialReach: window.reach, openingSentenceTime: window.landing,
      laterLimit: window.laterLimit,
      play: { [weak self, weak playback, weak offerModel] offset in
        // The first tap accepts the offer from that sentence; later taps just play.
        if let self, let offerModel, self.hasAccepted == false,
          offerModel.offer?.itemID == window.itemID
        {
          self.hasAccepted = true
          Task { await offerModel.accept(from: offset) }
        } else {
          playback?.play(fromGlobalOffset: offset)
        }
      })
  }
}
