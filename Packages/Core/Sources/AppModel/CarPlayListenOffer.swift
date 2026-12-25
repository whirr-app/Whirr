import Persistence

/// The car's listen offer copy. Alert titles are variants, longest
/// first, as the car picks the one that fits.
public enum CarPlayListenOfferCopy {
  public static func askTitles(gap: Double?) -> [String] {
    let named = ReaderCopy.listenOfferTitle(gap: gap)
    let plain = ReaderCopy.listenOfferTitle(gap: nil)
    return named == plain ? [plain] : [named, plain]
  }

  public static let jump = ReaderCopy.listenOfferFromPage
  public static let resume = "Resume"
  public static let finding = ["Finding your place…", "Finding…"]
  public static let notFound = ["Couldn’t find your page.", "Page not found"]
  public static let alreadyPast = ["You’d already listened past your page.", "Already past it"]
  public static let dismiss = "OK"

  /// How long the car waits for the page before resuming.
  public static let findDeadline: Duration = .seconds(10)
}

/// A `ReaderPickUpAudio` that refuses to load or play once its lease has gone.
@MainActor
final class CarPlayLeasedPickUpAudio: ReaderPickUpAudio {
  private let inner: any ReaderPickUpAudio
  private let holds: @MainActor () -> Bool

  init(inner: any ReaderPickUpAudio, holds: @escaping @MainActor () -> Bool) {
    self.inner = inner
    self.holds = holds
  }

  func isAudioDownloaded(itemID: String) async -> Bool {
    await inner.isAudioDownloaded(itemID: itemID)
  }

  func loadedSource(itemID: String) async -> LookBackSource? {
    guard holds() else { return nil }
    let source = await inner.loadedSource(itemID: itemID)
    return holds() ? source : nil
  }

  func play(itemID: String, from time: Double) {
    guard holds() else { return }
    inner.play(itemID: itemID, from: time)
  }

  func offerInputs(itemID: String) async -> ReaderPickUpOfferInputs? {
    await inner.offerInputs(itemID: itemID)
  }

  func readFromHereRequest(itemID: String) async -> ReaderPickUpRequest? {
    guard holds() else { return nil }
    return await inner.readFromHereRequest(itemID: itemID)
  }

  func loadedPlayhead(itemID: String) async -> Double? {
    await inner.loadedPlayhead(itemID: itemID)
  }

  func observeAudioDownloadStatus(itemID: String) -> AsyncStream<ItemDownloadStatus> {
    inner.observeAudioDownloadStatus(itemID: itemID)
  }

  func awaitLocalAudio(itemID: String) async {
    guard holds() else { return }
    await inner.awaitLocalAudio(itemID: itemID)
  }

  func playbackRate(itemID: String) -> Double {
    inner.playbackRate(itemID: itemID)
  }
}
