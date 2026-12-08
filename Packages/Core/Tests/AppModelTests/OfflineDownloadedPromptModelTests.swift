import Foundation
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// Only a confirmed outage, `.unreachable(.noNetworkPath)`, offers the prompt: a believed server
/// outage (`.serverUnreachable`) can stay latched long after the server is back. Once the model has
/// any evidence, every other state undoes a Downloaded filter the prompt turned on.
@MainActor
@Suite struct OfflineDownloadedPromptModelTests {
  private nonisolated static let noNetwork = ServerReachability.unreachable(
    .noNetworkPath, since: Date(timeIntervalSince1970: 0))
  private nonisolated static let serverDown = ServerReachability.unreachable(
    .serverUnreachable, since: Date(timeIntervalSince1970: 0))

  // MARK: - Outages

  @Test("the cold-launch unknown opens no outage and offers nothing")
  func unknownOpensNoOutage() {
    let (prompt, _) = Self.prompt()

    prompt.observe(.unknown)

    #expect(prompt.outageID == nil)
    #expect(prompt.isOffered == false)
  }

  @Test("no network path opens an outage and offers the prompt")
  func noNetworkPathOpensOutage() {
    let (prompt, _) = Self.prompt()

    prompt.observe(Self.noNetwork)

    #expect(prompt.outageID != nil)
    #expect(prompt.isOffered)
  }

  @Test("a believed server outage never offers the prompt")
  func serverUnreachableNeverOffers() {
    let (prompt, _) = Self.prompt()

    prompt.observe(Self.serverDown)

    #expect(prompt.outageID == nil)
    #expect(prompt.isOffered == false)
  }

  @Test("a republished no-network state stays in the same outage")
  func republishedNoNetworkKeepsTheSameOutage() {
    let (prompt, _) = Self.prompt()
    prompt.observe(Self.noNetwork)
    let outage = prompt.outageID

    prompt.observe(.unreachable(.noNetworkPath, since: Date(timeIntervalSince1970: 60)))

    #expect(prompt.outageID == outage)
  }

  @Test("the prompt is not offered while Downloaded is already on")
  func downloadedAlreadyOnIsNotOffered() {
    let (prompt, browse) = Self.prompt()
    browse.updateDownloadedOnly(true)

    prompt.observe(Self.noNetwork)

    #expect(prompt.isOffered == false)
  }

  // MARK: - Show and dismiss

  @Test("showing downloaded turns on the prompt's filter and withdraws the offer")
  func showDownloadedAppliesPromptFilter() {
    let (prompt, browse) = Self.prompt()
    prompt.observe(Self.noNetwork)

    prompt.showDownloaded()

    #expect(browse.downloadedOnlyOrigin == .offlinePrompt)
    #expect(prompt.isOffered == false)
  }

  @Test("a dismissal hides the prompt for the current outage only")
  func dismissHidesForTheCurrentOutageOnly() {
    let (prompt, _) = Self.prompt()
    prompt.observe(Self.noNetwork)

    prompt.dismiss()
    #expect(prompt.isOffered == false)
    prompt.observe(Self.noNetwork)
    #expect(prompt.isOffered == false, "a republished state is the same outage")

    prompt.observe(.unknown)
    prompt.observe(Self.noNetwork)
    #expect(prompt.isOffered, "the next outage offers again")
  }

  @Test("an outage after the device is back online is not dismissed")
  func nextOutageAfterReachableIsNotDismissed() {
    let (prompt, _) = Self.prompt()
    prompt.observe(Self.noNetwork)
    prompt.dismiss()

    prompt.observe(.reachable)
    prompt.observe(Self.noNetwork)

    #expect(prompt.isOffered)
  }

  // MARK: - Revert

  @Test(
    "every state other than no network undoes the prompt's filter",
    arguments: [ServerReachability.unknown, .reachable, serverDown])
  func backOnlineRevertsPromptFilter(state: ServerReachability) {
    let (prompt, browse) = Self.prompt()
    prompt.observe(Self.noNetwork)
    prompt.showDownloaded()

    prompt.observe(state)

    #expect(browse.filters == .unfiltered)
    #expect(prompt.outageID == nil)
  }

  @Test("a relaunch with the prompt's filter stored reverts at its first online evidence")
  func firstEvidenceRevertsWithNoOutageOpen() {
    let defaults = FakeBrowseFilterDefaults()
    BrowseFilterStorage.saveLibrary(
      BrowseFilters(downloadedOnly: true), origin: .offlinePrompt, to: defaults)
    let (prompt, browse) = Self.prompt(defaults: defaults)

    prompt.observe(.unknown)
    #expect(browse.filters.downloadedOnly, "no evidence yet: the cold-launch unknown keeps it")

    prompt.observe(.reachable)
    #expect(browse.filters == .unfiltered)
  }

  @Test("a relaunch that starts with no network path keeps the prompt's stored filter")
  func relaunchOfflineKeepsPromptFilter() {
    let defaults = FakeBrowseFilterDefaults()
    BrowseFilterStorage.saveLibrary(
      BrowseFilters(downloadedOnly: true), origin: .offlinePrompt, to: defaults)
    let (prompt, browse) = Self.prompt(defaults: defaults)

    prompt.observe(.unknown)
    prompt.observe(Self.noNetwork)

    #expect(browse.downloadedOnlyOrigin == .offlinePrompt)
  }

  @Test("a Downloaded filter the reader set survives the device coming back online")
  func reachableLeavesReaderFilter() {
    let (prompt, browse) = Self.prompt()
    browse.updateDownloadedOnly(true)
    prompt.observe(Self.noNetwork)

    prompt.observe(.reachable)

    #expect(browse.filters == BrowseFilters(downloadedOnly: true))
  }

  @Test("attaching the browse model applies the revert to the state already observed")
  func attachAppliesTheRevertRule() {
    let defaults = FakeBrowseFilterDefaults()
    BrowseFilterStorage.saveLibrary(
      BrowseFilters(downloadedOnly: true), origin: .offlinePrompt, to: defaults)
    let prompt = OfflineDownloadedPromptModel()
    prompt.observe(.reachable)

    let browse = Self.browseModel(defaults: defaults)
    prompt.attach(browse)

    #expect(browse.filters == .unfiltered)
  }

  // MARK: - Dismissal across a rebuild

  @Test("a dismissal carries into a rebuilt graph's prompt whose first outage follows")
  func adoptedDismissalHoldsAcrossRebuild() {
    let (outgoing, _) = Self.dismissedOutage()
    let (fresh, _) = Self.prompt()
    fresh.observe(.unknown)

    fresh.adoptDismissal(from: outgoing)
    fresh.observe(Self.noNetwork)

    #expect(fresh.isOffered == false)
  }

  @Test("a dismissal carries into a rebuilt prompt that has already opened its outage")
  func adoptedDismissalCoversAnAlreadyOpenOutage() {
    let (outgoing, _) = Self.dismissedOutage()
    let (fresh, _) = Self.prompt()
    fresh.observe(Self.noNetwork)

    fresh.adoptDismissal(from: outgoing)

    #expect(fresh.isOffered == false)
  }

  @Test("a carried dismissal ends at the rebuilt prompt's first online evidence")
  func adoptedDismissalEndsAtOnlineEvidence() {
    let (outgoing, _) = Self.dismissedOutage()
    let (fresh, _) = Self.prompt()

    fresh.adoptDismissal(from: outgoing)
    fresh.observe(.reachable)
    fresh.observe(Self.noNetwork)

    #expect(fresh.isOffered)
  }

  @Test("a rebuilt prompt that has already seen the device online carries nothing")
  func adoptionAfterOnlineEvidenceCarriesNothing() {
    let (outgoing, _) = Self.dismissedOutage()
    let (fresh, _) = Self.prompt()
    fresh.observe(.reachable)

    fresh.adoptDismissal(from: outgoing)
    fresh.observe(Self.noNetwork)

    #expect(fresh.isOffered)
  }

  @Test("only a dismissal of the open outage carries", arguments: [false, true])
  func onlyAnOpenDismissedOutageCarries(outageClosed: Bool) {
    let (outgoing, _) = Self.prompt()
    outgoing.observe(Self.noNetwork)
    if outageClosed {
      outgoing.dismiss()
      outgoing.observe(.reachable)
    }
    let (fresh, _) = Self.prompt()

    fresh.adoptDismissal(from: outgoing)
    fresh.observe(Self.noNetwork)

    #expect(fresh.isOffered)
  }

  // MARK: - Binding to connectivity

  @Test("binding delivers the connectivity model's current and later states")
  func bindFollowsConnectivity() async {
    let monitor = Self.makeMonitor()
    let connectivity = ConnectivityModel(monitor: monitor)
    let (prompt, _) = Self.prompt()

    prompt.bind(to: connectivity)
    await monitor.receive(.transportFailure)
    #expect(await waitUntil { prompt.isOffered })

    await monitor.receive(.responded)
    #expect(await waitUntil { prompt.isOffered == false && prompt.outageID == nil })
  }

  // MARK: - Fixtures

  private static func prompt(
    defaults: FakeBrowseFilterDefaults = FakeBrowseFilterDefaults()
  ) -> (OfflineDownloadedPromptModel, LibraryBrowseModel) {
    let browse = browseModel(defaults: defaults)
    let prompt = OfflineDownloadedPromptModel()
    prompt.attach(browse)
    return (prompt, browse)
  }

  private static func dismissedOutage() -> (OfflineDownloadedPromptModel, LibraryBrowseModel) {
    let (prompt, browse) = prompt()
    prompt.observe(noNetwork)
    prompt.dismiss()
    return (prompt, browse)
  }

  private static func browseModel(defaults: FakeBrowseFilterDefaults) -> LibraryBrowseModel {
    LibraryBrowseModel(library: FakeLibraryReading(), sync: FakeSyncCoordinating(), defaults: defaults)
  }

  /// A monitor whose path is unsatisfied, so one transport failure asserts `.noNetworkPath`.
  /// Backgrounded so no recovery probe races the test.
  private static func makeMonitor() -> ServerReachabilityMonitor {
    let lifecycle = FakeAppLifecycle()
    lifecycle.isForeground = false
    return ServerReachabilityMonitor(
      path: OfflinePathObserving(),
      probe: NoOpProbe(),
      appLifecycle: lifecycle,
      clock: FakeSyncClock(),
      scheduler: FakePlaybackCadenceScheduling(),
      timeoutScheduler: FakePlaybackCadenceScheduling())
  }
}

private struct OfflinePathObserving: PathObserving {
  let currentPath = PathSnapshot(isSatisfied: false, isCellular: false, isConstrained: false)

  func startObserving(onUpdate: @escaping @Sendable (PathSnapshot) -> Void) {}
  func stopObserving() {}
}

private struct NoOpProbe: ServerStatusProbing {
  func probeServerStatus() async throws {}
}
