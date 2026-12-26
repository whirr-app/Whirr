import AppModel
import Foundation
import Persistence
import Testing
import WatchProtocol

@testable import Whirr

/// The phone's half of a Watch with no Audiobookshelf account (ADR 0022): the app's capabilities
/// are kept whatever account a report names, a playing report stamped for the Watch install
/// reaches only the native start gate, and podcasts-only composes that gate with no account graph.
@MainActor
@Suite("Watch for podcasts-only listeners, phone side", .serialized)
struct WatchPodcastsOnlyPhoneTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  // MARK: Capability record

  @Test("the capability record keeps the newest report whatever its account")
  func capabilityRecordKeepsTheNewestReport() throws {
    let record = WatchAppCapabilityRecord(defaults: Self.defaults())
    #expect(record.load() == nil)

    #expect(try record.record(Self.status(stamp: nil, at: now, capabilities: ["enclosureFetch"])))
    #expect(record.load() == ["enclosureFetch"])
    // An older report replayed later does not win.
    #expect(try !record.record(Self.status(stamp: nil, at: now.addingTimeInterval(-60), capabilities: [])))
    #expect(record.load() == ["enclosureFetch"])
    #expect(try record.record(Self.status(stamp: Self.device(), at: now.addingTimeInterval(60), capabilities: [])))
    #expect(record.load() == [])
  }

  @Test("readiness reads the capability record with no account bound")
  func readinessHoldsWithNoAccount() throws {
    let model = WatchPhoneSetupModel(
      sender: { _, _ in nil }, installState: { .ready }, defaults: Self.defaults())
    model.refreshInstallState()
    #expect(model.watchAppReadiness == .unknown)
    try model.capabilityRecord.record(Self.status(stamp: nil, at: now, capabilities: ["enclosureFetch"]))
    #expect(model.watchAppReadiness == .canFetch)
  }

  // MARK: Bridge routing

  /// The bridge forwards every decoded report; setup owns the account check, so the capabilities
  /// land while a phone with no account bound records no confirmation.
  @Test("a status report's capabilities are kept before the account check")
  func statusReportCapabilitiesSkipTheAccountCheck() throws {
    let model = WatchPhoneSetupModel(
      sender: { _, _ in nil }, installState: { .ready }, defaults: Self.defaults())
    model.refreshInstallState()
    let bridge = WatchPhoneBridge(bootstrap: {})
    bridge.storeCapabilities = { _ = model.capabilityRecord.record($0) }
    bridge.storeStatusReport = { model.acceptStatusReport($0) }

    bridge.acceptStatusReport(try Self.encode(Self.status(stamp: nil, at: now, capabilities: ["enclosureFetch"])))

    #expect(model.watchAppReadiness == .canFetch)
    #expect(model.lastConfirmed == nil, "a report with no account bound reached the account record")
    #expect(model.reportedAccount == .unknown)
  }

  @Test("a device-stamped playing report goes only to the native gate")
  func deviceStampedPlayingReportIsRoutedApart() throws {
    let bridge = WatchPhoneBridge(bootstrap: {})
    var accountReports = 0
    var deviceReports: [WatchPlayingReport] = []
    bridge.storePlayingReport = { _ in accountReports += 1 }
    bridge.storeDevicePlayingReport = { deviceReports.append($0) }
    let native = try WatchNativeSelection(feedID: "7", episodeID: "e1")

    let device = try WatchPlayingReport(
      accountStamp: Self.device(), selection: nil, playing: true, observedAt: now, nativeSelection: native)
    bridge.acceptPlayingReport(try Self.encode(device))
    // A device stamp never names an Audiobookshelf title, and an account stamp with no account
    // bound is dropped as before.
    let deviceNamingABook = try WatchPlayingReport(
      accountStamp: Self.device(), selection: WatchABSSelection(itemID: "book", episodeID: nil),
      playing: true, observedAt: now)
    bridge.acceptPlayingReport(try Self.encode(deviceNamingABook))
    let account = try WatchPlayingReport(
      accountStamp: Self.account(), selection: nil, playing: true, observedAt: now, nativeSelection: native)
    bridge.acceptPlayingReport(try Self.encode(account))

    #expect(deviceReports == [device])
    #expect(accountReports == 0)
  }

  @Test("the native gate reads the newest of the account's and the install's reports")
  func nativeGateReadsTheNewestReport() throws {
    let runtime = WatchCompanionRuntime()
    let native = try WatchNativeSelection(feedID: "7", episodeID: "e1")
    #expect(runtime.nativeGateReport == nil)
    let device = try WatchPlayingReport(
      accountStamp: Self.device(), selection: nil, playing: true, observedAt: now, nativeSelection: native)
    runtime.nativePlayingReport = device
    #expect(runtime.nativeGateReport == device)
  }

  // MARK: Presentation

  @Test("the podcasts-only Watch screen says what to fix first")
  func podcastsOnlyStatusCopy() {
    let status = WatchPodcastsOnlyPresentation.status
    #expect(status(WatchSetupCopy.notPaired, .canFetch) == WatchSetupCopy.notPaired)
    #expect(status(nil, .canFetch) == "Whirr on your Watch is ready for episodes.")
    #expect(status(nil, .needsUpdate) == "Update Whirr on your Watch to receive episodes.")
    #expect(status(nil, .unknown) == "Open Whirr on your Watch once so it can receive episodes.")
  }

  // MARK: Composition

  @Test("podcasts-only composes the native start gate and no account graph")
  func podcastsOnlyBindsTheNativeGate() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let runtime = WatchCompanionRuntime()
    let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
    let database = try AppDatabase.inMemory()
    let composition = RootComposition(
      hardware: hardware, mode: .automatic, database: database,
      accountState: AccountLaunchState(account: nil, removalIsPending: false, podcastsOnlyModeEnabled: true),
      applicationSupportDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(
        "whirr-watch-podcasts-only-\(UUID().uuidString)", isDirectory: true),
      watchCompanionRuntime: runtime,
      deviceInstallIdentity: PodcastsOnlyDeviceIdentity(token: "watch-podcasts-only-device"))

    #expect(composition.environment.composition == .podcastsOnly)
    #expect(composition.watchCataloguePublisher == nil)
    #expect(runtime.bridge.isBound == false)
    #expect(composition.root.playback.authorizePlaybackStart != nil, "a phone start asks no Watch")
    #expect(runtime.podcastsOnlyPlayback != nil)

    await composition.logoutPreflight.prepareForLogout()
    #expect(composition.root.playback.authorizePlaybackStart == nil)
    #expect(runtime.podcastsOnlyPlayback == nil)
  }

  // MARK: Fixtures

  private static func defaults() -> UserDefaults {
    let name = "whirr-watch-podcasts-only-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  private static func device() throws -> WatchAccountStamp {
    try WatchAccountStamp.device(installID: "install-1")
  }

  private static func account() throws -> WatchAccountStamp {
    try WatchAccountStamp(
      accountIdentityHash: String(repeating: "a", count: 64), serverIdentityHash: String(repeating: "b", count: 64))
  }

  private static func status(stamp: WatchAccountStamp?, at date: Date, capabilities: Set<String>) throws
    -> WatchStatusReport
  {
    try WatchStatusReport(accountStamp: stamp, reportedAt: date, capabilities: capabilities)
  }

  private static func encode<Value: WatchWireValue>(_ value: Value) throws -> Data {
    try WatchWireCodec.encode(value)
  }
}

/// A device token for the podcasts-only composition: the test host has no readable Keychain item.
private struct PodcastsOnlyDeviceIdentity: DeviceInstallIdentity {
  let token: String
  func currentToken() -> DeviceInstallTokenRead { .token(token) }
}
