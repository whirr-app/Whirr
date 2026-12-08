import AppModel
import CarPlay
import Observation
import Persistence

/// What the car needs of Play's listen offer; `ListenOfferModel` in the app, a fake in tests.
@MainActor
protocol CarPlayListenOffering: AnyObject {
  var listenOfferGap: Double? { get }
  var status: ListenOfferStatus? { get }
  func offersOnPlay(isFinished: Bool, isPlaying: Bool) async -> Bool
  func listenFromPage()
  func resumeListening()
  func cancel()
}

extension ListenOfferModel: CarPlayListenOffering {}

/// One listen offer on the car, from its ask to the end of its find.
@MainActor
final class CarPlayListenOfferRun {
  let offer: any CarPlayListenOffering
  let selection: CarPlaySelection
  var deadline: Task<Void, Never>?

  init(offer: any CarPlayListenOffering, selection: CarPlaySelection) {
    self.offer = offer
    self.selection = selection
  }
}

/// Carries the offer a selection's decision built back to the tap that made it. A tap that
/// joined the selection has none, so a double tap asks once.
@MainActor
final class CarPlayListenOfferDecision {
  var offer: (any CarPlayListenOffering)?
}

/// Play's listen offer on the car. Every
/// outcome but a found place resumes the selection as a plain tap, so the car is never left
/// silent by the offer.
extension CarPlayCoordinator {
  /// The offer to ask with, or nil to start as a plain tap: only a whole audiobook that is not
  /// already playing here, and only when the policy asks.
  func offerToAsk(
    for selection: CarPlaySelection, graph: CarPlayGraph
  ) async -> (any CarPlayListenOffering)? {
    let itemID: String
    switch selection {
    case .play(let identity, let chapter):
      guard chapter == nil, identity.episodeID == nil else { return nil }
      itemID = identity.itemID
    case .resumeLastPlayed:
      guard let resumed = await graph.resumeBookID() else { return nil }
      itemID = resumed
    case .playList, .playFromList:
      // The offer is for books; a list plays podcast episodes.
      return nil
    }
    guard graph.isPlaybackIntended(itemID) == false, let offer = graph.listenOffer(itemID) else {
      return nil
    }
    return await offer.offersOnPlay(isFinished: false, isPlaying: false) ? offer : nil
  }

  func ask(_ offer: any CarPlayListenOffering, for selection: CarPlaySelection) {
    listenOffer = CarPlayListenOfferRun(offer: offer, selection: selection)
    presentReplacing(
      CPAlertTemplate(
        titleVariants: CarPlayListenOfferCopy.askTitles(gap: offer.listenOfferGap),
        actions: [
          CPAlertAction(title: CarPlayListenOfferCopy.jump, style: .default) { [weak self] _ in
            self?.jumpToPage()
          },
          CPAlertAction(title: CarPlayListenOfferCopy.resume, style: .cancel) { [weak self] _ in
            self?.resumeFromOffer(notice: nil)
          },
        ]))
  }

  /// Ends the offer without starting anything: a new tap, a failure's alert or the graph going.
  func endListenOffer() {
    guard let run = listenOffer else { return }
    listenOffer = nil
    run.deadline?.cancel()
    run.offer.cancel()
    dismissAlert()
  }

  /// Presents `template`, first dismissing what is shown: the car silently drops a present while
  /// a template is presented.
  func presentReplacing(_ template: CPAlertTemplate) {
    if alertIsShown { interface.dismissAlert() }
    alertIsShown = true
    interface.presentAlert(template)
  }

  private func jumpToPage() {
    guard let run = listenOffer else { return }
    run.offer.listenFromPage()
    presentReplacing(
      CPAlertTemplate(
        titleVariants: CarPlayListenOfferCopy.finding,
        actions: [
          CPAlertAction(title: CarPlayListenOfferCopy.resume, style: .cancel) { [weak self] _ in
            self?.resumeFromOffer(notice: nil)
          }
        ]))
    // The find loads the book paused, so the car is quiet while it runs.
    let deadline = findDeadline
    run.deadline = Task { [weak self] in
      try? await Task.sleep(for: deadline)
      guard Task.isCancelled == false, let self, self.listenOffer === run else { return }
      self.resumeFromOffer(notice: CarPlayListenOfferCopy.notFound)
    }
    follow(run)
  }

  private func follow(_ run: CarPlayListenOfferRun) {
    withObservationTracking {
      _ = run.offer.status
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in self?.findChanged(run) }
    }
  }

  private func findChanged(_ run: CarPlayListenOfferRun) {
    // An ended run has already been cancelled, which itself changes the status.
    guard listenOffer === run, isConnected else { return }
    switch run.offer.status {
    case .finding:
      follow(run)
    case nil:
      // Found: the offer is playing the book from the page.
      finish(run)
      dismissAlert()
      show(.nowPlaying)
    case .notFound:
      resumeFromOffer(notice: CarPlayListenOfferCopy.notFound)
    case .alreadyPast:
      // Resume from where the audio already was, and say so.
      run.offer.resumeListening()
      finish(run)
      show(.nowPlaying)
      presentNotice(CarPlayListenOfferCopy.alreadyPast)
    }
  }

  private func finish(_ run: CarPlayListenOfferRun) {
    run.deadline?.cancel()
    listenOffer = nil
  }

  /// Resume: the selection as a plain tap, exactly as it starts without the offer. `notice`
  /// says why when the find gave up.
  private func resumeFromOffer(notice: [String]?) {
    guard let run = listenOffer else { return }
    endListenOffer()
    select(run.selection, asks: false) {}
    if let notice { presentNotice(notice) }
  }

  private func presentNotice(_ titles: [String]) {
    presentReplacing(
      CPAlertTemplate(
        titleVariants: titles,
        actions: [
          CPAlertAction(title: CarPlayListenOfferCopy.dismiss, style: .cancel) { [weak self] _ in
            self?.dismissAlert()
          }
        ]))
  }
}
