import AppModel
import SwiftUI

/// The setup sheet's switches, held until Turn On so Not Now leaves every setting as it was.
struct AdSkipSetupChoices: Equatable {
  var onlyWhileCharging: Bool
  var transcribeOvernight: Bool
  /// Shown only while automatic downloads are off, so there is no stored value to seed from; it
  /// starts on. Written by `AdSkipSetupDownloads`, not by `commit(on:)`.
  var downloadNewEpisodes: Bool

  init(onlyWhileCharging: Bool, transcribeOvernight: Bool, downloadNewEpisodes: Bool = true) {
    self.onlyWhileCharging = onlyWhileCharging
    self.transcribeOvernight = transcribeOvernight
    self.downloadNewEpisodes = downloadNewEpisodes
  }

  /// The stored values, with no default of the sheet's own.
  init(seededFrom model: AdSkipSettingsModel) {
    self.init(
      onlyWhileCharging: model.isOnlyWhileCharging,
      transcribeOvernight: model.isTranscribingOvernight)
  }

  /// Writes the switches, then turns the setting on. The asset is read here, at the tap, never
  /// when the sheet opened: `confirmDownload` from a running download cancels it and starts over.
  /// False, with nothing written, while the asset is unread or there is no recogniser.
  @discardableResult
  func commit(on model: AdSkipSettingsModel) -> Bool {
    guard let acceptance = AdSkipOfferPresentation.acceptance(for: model.asset) else { return false }
    model.setOnlyWhileCharging(onlyWhileCharging)
    model.setTranscribeOvernight(transcribeOvernight)
    switch acceptance {
    case .enable: model.setToggle(true)
    // The sheet's footnote is the consent; the download waits for Wi-Fi.
    case .confirmDownload: model.confirmDownload(allowingCellular: false)
    }
    return true
  }

  /// Turn On with the sheet's downloads row: automatic downloads first, since that write can
  /// fail, then `commit(on:)`. A failed download write does not hold Reduce Ads back. Nil, with
  /// nothing written, while the asset is unread or there is no recogniser.
  func commit(
    on model: AdSkipSettingsModel, downloads: AdSkipSetupDownloads?
  ) async -> AdSkipSetupOutcome? {
    guard AdSkipOfferPresentation.acceptance(for: model.asset) != nil else { return nil }
    var downloadsFailed = false
    if downloadNewEpisodes, let downloads, downloads.targets.isEmpty == false {
      downloadsFailed = await downloads.turnOn(downloads.targets) == false
    }
    guard commit(on: model) else { return nil }
    return AdSkipSetupOutcome(downloadsFailed: downloadsFailed)
  }
}

struct AdSkipSetupOutcome: Equatable {
  var downloadsFailed: Bool
}
