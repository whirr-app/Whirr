import AppModel
import Foundation
import Persistence
import TestSupport
import Testing

@testable import Whirr

/// The Reduce Ads setup sheet's staged switches and what Turn On and Not Now write.
@MainActor
@Suite("Ad skip setup choices")
struct AdSkipSetupChoicesTests {
  typealias Installer = AdSkipSettingsModelTests.Installer
  typealias Network = AdSkipSettingsModelTests.Network

  private func defaults() throws -> UserDefaults {
    let name = "AdSkipSetupChoicesTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  private func model(
    _ installer: Installer, network: Network = Network(), defaults: UserDefaults
  ) -> AdSkipSettingsModel {
    AdSkipSettingsModel(
      installer: installer, network: network, defaults: defaults, onInstalled: {}, onForget: {})
  }

  @Test("the switches start from the stored preferences, both off until chosen")
  func seeds() async throws {
    let defaults = try defaults()
    let fresh = model(Installer(.installed), defaults: defaults)
    #expect(AdSkipSetupChoices(seededFrom: fresh) == .init(onlyWhileCharging: false, transcribeOvernight: false))

    defaults.set(true, forKey: AdSkipPreference.onlyWhileChargingKey)
    defaults.set(true, forKey: TranscribeOvernightPreference.key)
    let chosen = model(Installer(.installed), defaults: defaults)
    #expect(AdSkipSetupChoices(seededFrom: chosen) == .init(onlyWhileCharging: true, transcribeOvernight: true))
  }

  @Test("with the speech model installed, Turn On writes both switches and turns the setting on")
  func commitInstalled() async throws {
    let defaults = try defaults()
    let model = model(Installer(.installed), defaults: defaults)
    await model.refresh()
    let choices = AdSkipSetupChoices(onlyWhileCharging: true, transcribeOvernight: true)

    #expect(choices.commit(on: model))

    #expect(defaults.bool(forKey: AdSkipPreference.onlyWhileChargingKey))
    #expect(TranscribeOvernightPreference.isEnabled(in: defaults))
    #expect(AdSkipPreference.isEnabled(in: defaults))
    #expect(model.isConfirmingDownload == false)
    #expect(model.asset == .installed)
  }

  @Test("a switch left off is written off, so the choice is recorded either way")
  func commitWritesOff() async throws {
    let defaults = try defaults()
    defaults.set(true, forKey: TranscribeOvernightPreference.key)
    let model = model(Installer(.installed), defaults: defaults)
    await model.refresh()

    #expect(AdSkipSetupChoices(onlyWhileCharging: false, transcribeOvernight: false).commit(on: model))

    #expect(defaults.object(forKey: AdSkipPreference.onlyWhileChargingKey) as? Bool == false)
    #expect(TranscribeOvernightPreference.isEnabled(in: defaults) == false)
  }

  @Test("without the speech model, Turn On is the consent: it downloads on Wi-Fi")
  func commitDownloadsOnWiFi() async throws {
    let defaults = try defaults()
    let installer = Installer(.notInstalled)
    let network = Network()
    let model = model(installer, network: network, defaults: defaults)
    await model.refresh()

    #expect(AdSkipSetupChoices(seededFrom: model).commit(on: model))

    #expect(model.asset == .waitingForWiFi)
    #expect(model.isConfirmingDownload == false)
    #expect(AdSkipPreference.isEnabled(in: defaults))
    network.connect()
    await model.waitForDownload()
    #expect(installer.installs.withLock { $0 } == 1)
  }

  @Test("Turn On after a download began reads the asset at the tap and does not restart it")
  func commitAfterDownloadBegan() async throws {
    let defaults = try defaults()
    let network = Network()
    let model = model(Installer(.notInstalled), network: network, defaults: defaults)
    await model.refresh()
    // The sheet opened while the model was absent; Settings then started a Wi-Fi download.
    let choices = AdSkipSetupChoices(seededFrom: model)
    model.confirmDownload(allowingCellular: false)
    #expect(model.asset == .waitingForWiFi)
    defaults.removeObject(forKey: AdSkipPreference.key)

    #expect(choices.commit(on: model))

    #expect(model.asset == .waitingForWiFi)
    #expect(network.waits.withLock { $0 } <= 1)
    #expect(AdSkipPreference.isEnabled(in: defaults))
    network.connect()
    await model.waitForDownload()
  }

  @Test("while the speech model is unread, Turn On writes nothing")
  func commitRefusedWhileChecking() throws {
    let defaults = try defaults()
    let model = model(Installer(.installed), defaults: defaults)
    #expect(model.asset == .checking)

    #expect(AdSkipSetupChoices(onlyWhileCharging: true, transcribeOvernight: true).commit(on: model) == false)

    #expect(defaults.object(forKey: AdSkipPreference.key) == nil)
    #expect(defaults.object(forKey: AdSkipPreference.onlyWhileChargingKey) == nil)
    #expect(defaults.object(forKey: TranscribeOvernightPreference.key) == nil)
  }

  @Test("Not Now from the offer writes only the offer's answered flag; from Settings, nothing")
  func notNow() throws {
    let defaults = try defaults()
    let store = AdSkipOfferStore(defaults: defaults)

    AdSkipSetupPresentation.notNow(from: .settings, store: store)
    #expect(store.isAnswered == false)

    AdSkipSetupPresentation.notNow(from: .offer, store: store)
    #expect(store.isAnswered)
    #expect(store.hasChosenSetting == false)
    #expect(defaults.object(forKey: AdSkipPreference.onlyWhileChargingKey) == nil)
    #expect(defaults.object(forKey: TranscribeOvernightPreference.key) == nil)
  }

  @Test("Settings raises the sheet for turning on only while no choice is recorded")
  func settingsPresents() {
    let presents = AdSkipSetupPresentation.presentsFromSettings
    #expect(presents(true, false))
    #expect(presents(true, true) == false)
    #expect(presents(false, false) == false)
  }

  @Test("Download New Episodes starts on, and its reason promises no particular episode")
  func downloadsDefault() throws {
    let model = model(Installer(.installed), defaults: try defaults())
    #expect(AdSkipSetupChoices(seededFrom: model).downloadNewEpisodes)
    #expect(AdSkipSetupPresentation.downloadNewEpisodesDetail.contains("every") == false)
    #expect(AdSkipSetupPresentation.downloadNewEpisodesDetail.contains("all") == false)
  }

  @Test("with the row on, Turn On switches automatic downloads on, then Reduce Ads")
  func commitWithDownloads() async throws {
    let defaults = try defaults()
    let model = model(Installer(.installed), defaults: defaults)
    await model.refresh()
    let downloads = try await AdSkipSetupDownloadsTests.loaded(writer: nil)
    let choices = AdSkipSetupChoices(onlyWhileCharging: false, transcribeOvernight: false)

    #expect(await choices.commit(on: model, downloads: downloads) == .init(downloadsFailed: false))
    #expect(AdSkipPreference.isEnabled(in: defaults))
    _ = await awaitCondition(
      "the store reports on", observing: { "\(downloads.targets)" },
      until: { downloads.targets.isEmpty })
  }

  @Test("with the row off, Turn On leaves automatic downloads as they were")
  func commitWithoutDownloads() async throws {
    let defaults = try defaults()
    let model = model(Installer(.installed), defaults: defaults)
    await model.refresh()
    let downloads = try await AdSkipSetupDownloadsTests.loaded(
      writer: FailingPodcastSettingsWriter())
    var choices = AdSkipSetupChoices(onlyWhileCharging: false, transcribeOvernight: false)
    choices.downloadNewEpisodes = false

    // The writer refuses everything: a write would read as a failure.
    #expect(await choices.commit(on: model, downloads: downloads) == .init(downloadsFailed: false))
    #expect(AdSkipPreference.isEnabled(in: defaults))
  }

  @Test("a failed download write still turns Reduce Ads on, and says so")
  func commitDownloadsFail() async throws {
    let defaults = try defaults()
    let model = model(Installer(.installed), defaults: defaults)
    await model.refresh()
    let downloads = try await AdSkipSetupDownloadsTests.loaded(
      writer: FailingPodcastSettingsWriter())
    let choices = AdSkipSetupChoices(onlyWhileCharging: false, transcribeOvernight: false)

    #expect(await choices.commit(on: model, downloads: downloads) == .init(downloadsFailed: true))
    #expect(AdSkipPreference.isEnabled(in: defaults))
  }

  @Test("while the speech model is unread, Turn On writes no download either")
  func commitDownloadsRefusedWhileChecking() async throws {
    let model = model(Installer(.installed), defaults: try defaults())
    let downloads = try await AdSkipSetupDownloadsTests.loaded(writer: nil)
    let choices = AdSkipSetupChoices(onlyWhileCharging: false, transcribeOvernight: false)

    #expect(await choices.commit(on: model, downloads: downloads) == nil)
    #expect(downloads.targets == [.server])
  }

  @Test("the done line says where the speech model is")
  func doneDetail() {
    let detail = AdSkipSetupPresentation.doneDetail
    #expect(detail(.installed) == AdSkipSetupPresentation.doneInstalled)
    #expect(detail(.waitingForWiFi) == AdSkipSetupPresentation.doneWaitingForWiFi)
    #expect(detail(.downloading(0.4)) == AdSkipSetupPresentation.doneDownloading)
    #expect(detail(.failed) == AdSkipSettingsCopy.failed)
    for line in [
      AdSkipSetupPresentation.doneInstalled, AdSkipSetupPresentation.doneWaitingForWiFi,
      AdSkipSetupPresentation.doneDownloading,
    ] {
      #expect(line.contains("·") == false)
    }
  }
}
