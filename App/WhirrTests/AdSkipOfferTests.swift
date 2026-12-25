import AppModel
import Foundation
import Testing

@testable import Whirr

/// The one-time Reduce Ads offer in the expanded player.
@MainActor
@Suite("Ad skip offer")
struct AdSkipOfferTests {
  typealias Presentation = AdSkipOfferPresentation

  private static let presentable = Presentation.Inputs(
    status: .notEnabled, asset: .notInstalled, hasChosenSetting: false, isAnswered: false,
    showings: 0, isCountedLoad: false)

  private func presents(_ change: (inout Presentation.Inputs) -> Void = { _ in }) -> Bool {
    var inputs = Self.presentable
    change(&inputs)
    return Presentation.shouldPresent(inputs)
  }

  private func defaults() throws -> UserDefaults {
    let name = "AdSkipOfferTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test("offered for an episode analysis would cover, with the setting off and never chosen")
  func presentsWhenActionable() {
    #expect(presents())
  }

  @Test("only the off-and-covered status offers")
  func otherStatusesDoNotOffer() {
    for status in [PlaybackAdAnalysisStatus.none, .checking, .waiting(.conditions), .waiting(.speechModel)] {
      #expect(presents { $0.status = status } == false)
    }
  }

  @Test("every asset state it can be acted on from offers; unread and unavailable do not")
  func assetStates() {
    for asset in [AdSkipSettingsModel.Asset.notInstalled, .failed, .installed, .downloading(nil), .waitingForWiFi] {
      #expect(presents { $0.asset = asset })
    }
    #expect(presents { $0.asset = .checking } == false)
    #expect(presents { $0.asset = .unavailable } == false)
  }

  @Test("a listener who has already chosen, either way and on any device, is not offered")
  func chosenIsNotOffered() {
    #expect(presents { $0.hasChosenSetting = true } == false)
  }

  @Test("answered is for good")
  func answeredIsNotOffered() {
    #expect(presents { $0.isAnswered = true } == false)
  }

  @Test("three counted showings, and the third stays up for its own load")
  func showingCount() {
    #expect(presents { $0.showings = 2 })
    #expect(presents { $0.showings = 3 } == false)
    #expect(
      presents {
        $0.showings = 3
        $0.isCountedLoad = true
      })
  }

  @Test("the store counts each load once, and reads the setting's key as the choice")
  func store() throws {
    let defaults = try defaults()
    let store = AdSkipOfferStore(defaults: defaults)
    #expect(store.showings == 0)
    #expect(store.isAnswered == false)
    #expect(store.hasChosenSetting == false)

    store.noteShown(forLoad: "show/a")
    store.noteShown(forLoad: "show/a")
    #expect(store.showings == 1)
    #expect(store.isCounted(load: "show/a"))
    store.noteShown(forLoad: "show/b")
    #expect(store.showings == 2)
    #expect(store.isCounted(load: "show/a") == false)

    // A relaunch counts the restored episode again.
    AdSkipOfferStore(defaults: defaults).noteShown(forLoad: "show/b")
    #expect(store.showings == 3)

    store.markAnswered()
    #expect(AdSkipOfferStore(defaults: defaults).isAnswered)

    defaults.set(false, forKey: AdSkipPreference.key)
    #expect(store.hasChosenSetting)
  }

  @Test("the offer's keys stay on this device")
  func keysStayLocal() {
    let synced = Set(ICloudSettingsSync.syncedKeys)
    #expect(synced.contains(AdSkipOfferStore.answeredKey) == false)
    #expect(synced.contains(AdSkipOfferStore.showingsKey) == false)
  }

  @Test("the overlay shows the status, else the offer, and neither while a receipt shows")
  func overlaySlot() {
    typealias Slot = AdSkipStatusOverlay.Slot
    let status = AdSkipStatusPresentation.Content(
      text: "Checking this episode for ads", systemImage: "waveform", offersCheckNow: false)
    #expect(Slot.resolve(receiptShowing: false, status: status, offerEligible: true) == .status(status))
    #expect(Slot.resolve(receiptShowing: false, status: nil, offerEligible: true) == .offer)
    #expect(Slot.resolve(receiptShowing: false, status: nil, offerEligible: false) == .none)
    #expect(Slot.resolve(receiptShowing: true, status: status, offerEligible: true) == .none)
    #expect(Slot.resolve(receiptShowing: true, status: nil, offerEligible: true) == .none)
  }
}
