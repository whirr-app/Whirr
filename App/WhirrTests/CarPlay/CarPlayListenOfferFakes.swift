import AppModel
import Observation

@testable import Whirr

/// Play's listen offer as the car drives it. `asks` decides at once; a test ends a find by
/// setting `status`, as the model does.
@MainActor
@Observable
final class FakeCarPlayListenOffer: CarPlayListenOffering {
  var listenOfferGap: Double?
  var status: ListenOfferStatus?

  @ObservationIgnored var asks = true
  @ObservationIgnored private(set) var decisions = 0
  @ObservationIgnored private(set) var jumps = 0
  @ObservationIgnored private(set) var resumes = 0
  @ObservationIgnored private(set) var cancels = 0

  init(gap: Double? = nil) {
    listenOfferGap = gap
  }

  func offersOnPlay(isFinished: Bool, isPlaying: Bool) async -> Bool {
    decisions += 1
    return asks
  }

  func listenFromPage() {
    jumps += 1
    status = .finding
  }

  func resumeListening() {
    guard status == .alreadyPast else { return }
    resumes += 1
    status = nil
  }

  func cancel() {
    cancels += 1
    if status == .finding { status = nil }
  }
}
