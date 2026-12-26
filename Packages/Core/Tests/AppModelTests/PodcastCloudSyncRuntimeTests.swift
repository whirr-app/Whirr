import Foundation
import GRDB
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel

/// The live lifetime against the fake cloud: consent starts and ends sessions, account rules
/// decide the namespace, and a session actually carries a follow from one device to another.
@Suite struct PodcastCloudSyncRuntimeTests {
  static let destination = PodcastCloudSyncRuntime.Destination(
    container: "iCloud.com.remoteconcern.whirr", environment: "development", zone: "PodcastState")
  static let feedURL = URL(string: "https://example.com/show.xml")!

  /// The shared waiter's serviced-poll budget without its own issue: every caller `#expect`s the
  /// result. A throwing condition counts as not yet met.
  static func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
    let outcome = await awaitCondition(
      "eventually", recordingIssue: false, until: { (try? await condition()) ?? false })
    if case .observed = outcome { return true }
    return false
  }

  @Test func aConsentedSessionCarriesAFollowAndWithdrawingConsentEndsIt() async throws {
    let server = FakePodcastCloudServer()
    let keyring = SharedPodcastCloudKeyring()
    let a = try Device(server: server, keyring: keyring)
    let b = try Device(server: server, keyring: keyring)
    defer {
      a.running.cancel()
      b.running.cancel()
    }

    #expect(a.consent.grant() && b.consent.grant())
    #expect(try await Self.eventually { await a.runtime.status() == .upToDate })
    #expect(try await Self.eventually { await b.runtime.status() == .upToDate })

    try await a.subscribe()
    try await a.runtime.syncNow()
    try await b.runtime.syncNow()
    #expect(try await b.feedCount() == 1, "B follows the show A followed")

    a.consent.revoke()
    #expect(try await Self.eventually { await a.runtime.isRunning == false })
    #expect(await a.runtime.status() == .off)
    await #expect(throws: PodcastCloudSyncCoordinatorError.notEnabled) { try await a.runtime.syncNow() }
  }

  /// ADR 0018: the session owns its coordinator, so ending the session frees it, with its engine.
  @Test func withdrawingConsentFreesTheSessionsCoordinator() async throws {
    let sessions = PodcastCloudCoordinatorWitness()
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring(), sessions: sessions)
    defer { device.running.cancel() }

    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(sessions.started == 1)
    #expect(sessions.alive)

    device.consent.revoke()
    #expect(try await Self.eventually { await device.runtime.isRunning == false })
    #expect(try await Self.eventually { sessions.alive == false }, "nothing keeps an ended session alive")
  }

  @Test func withoutReadinessConsentStartsNothing() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring(), destinationReady: false)
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.lastReconciledConsent == true })
    #expect(await device.runtime.isRunning == false)
    #expect(server.saveCount == 0)
    #expect(server.zoneExists == false)
  }

  @Test func aDifferentAccountTurnsSyncOffInsteadOfUploadingToIt() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(
      server: server, keyring: SharedPodcastCloudKeyring(), account: .available(userRecordID: "_other"),
      epochs: PodcastCloudAccountEpochState(epoch: 3, lastUserRecordID: "_user", bumpPending: false))
    defer { device.running.cancel() }
    try await device.subscribe()

    #expect(device.consent.grant())
    #expect(try await Self.eventually { device.consent.hasConsent() == false })
    #expect(await device.runtime.isRunning == false)
    #expect(server.saveCount == 0, "nothing reached the other account")

    // Enabling again is the explicit choice, and it opens a new namespace for the new account.
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(
      device.epochs.load() == PodcastCloudAccountEpochState(epoch: 4, lastUserRecordID: "_other", bumpPending: false))
  }

  @Test func anUnreadableAccountWaitsUntilTheNextActivation() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring(), account: .unknown)
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(
      try await Self.eventually { await device.runtime.status() == .waiting(until: nil) },
      "reads as offline, not as off")
    #expect(await device.runtime.isRunning == false)

    device.account.set(.available(userRecordID: "_user"))
    await device.runtime.sceneDidBecomeActive()
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
  }

  /// Launch swallows an installation that cannot resolve, so it must not read as "Off" here: the
  /// listener turned sync on and nothing is syncing.
  @Test func aStartThatCannotResolveTheInstallationReadsAsInterrupted() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(
      server: server, keyring: SharedPodcastCloudKeyring(), anchor: FakePodcastCloudInstallationAnchor(readsFail: true))
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .interrupted })
    #expect(await device.runtime.isRunning == false)

    device.anchor.setReadsFail(false)
    await device.runtime.sceneDidBecomeActive()
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
  }

  /// The screen offers Try Again as the retry, so it must be one.
  @Test func syncNowRetriesAStartThatFailed() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(
      server: server, keyring: SharedPodcastCloudKeyring(), anchor: FakePodcastCloudInstallationAnchor(readsFail: true))
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .interrupted })

    device.anchor.setReadsFail(false)
    try await device.runtime.syncNow()
    #expect(await device.runtime.isRunning)
    #expect(await device.runtime.status() == .upToDate)
  }

  /// Two consented devices on one fake cloud, both past the barrier.
  private func runningPair() async throws -> (Device, Device, FakePodcastCloudServer) {
    let server = FakePodcastCloudServer()
    let keyring = SharedPodcastCloudKeyring()
    let a = try Device(server: server, keyring: keyring)
    let b = try Device(server: server, keyring: keyring)
    #expect(a.consent.grant() && b.consent.grant())
    #expect(try await Self.eventually { await a.runtime.status() == .upToDate })
    #expect(try await Self.eventually { await b.runtime.status() == .upToDate })
    return (a, b, server)
  }

  /// iOS may suspend the app before the engine's own schedule sends, so leaving the foreground
  /// sends at once, inside the background time the platform grants.
  @Test func backgroundingSendsWhatIsPendingUnderBackgroundTime() async throws {
    let (a, b, _) = try await runningPair()
    defer {
      a.running.cancel()
      b.running.cancel()
    }

    try await a.subscribe()
    try await b.runtime.syncNow()
    #expect(try await b.feedCount() == 0, "nothing sends on its own in the fake")

    await a.runtime.sceneDidEnterBackground()
    #expect(a.backgroundTime.runs == 1)

    try await b.runtime.syncNow()
    #expect(try await b.feedCount() == 1)
  }

  /// A lock-screen pause never moves the scene, so a settled position sends on its own.
  @Test func aSettledPlaybackPositionIsSentUnderBackgroundTime() async throws {
    let (a, b, _) = try await runningPair()
    defer {
      a.running.cancel()
      b.running.cancel()
    }

    try await a.subscribe()
    a.runtime.playbackPositionSettled(episodeId: nil)

    #expect(
      try await Self.eventually {
        try await b.runtime.syncNow()
        return try await b.feedCount() == 1
      })
    #expect(a.backgroundTime.runs == 1)
  }

  @Test func becomingActiveFetchesWhatAnotherDeviceSentUnlessItJustFetched() async throws {
    let (a, b, server) = try await runningPair()
    defer {
      a.running.cancel()
      b.running.cancel()
    }

    try await a.subscribe()
    try await a.runtime.syncNow()

    await b.runtime.sceneDidBecomeActive()
    #expect(try await b.feedCount() == 0, "B fetched less than 30 seconds ago")

    server.advance(by: 31)
    await b.runtime.sceneDidBecomeActive()
    #expect(try await b.feedCount() == 1)
    #expect(b.backgroundTime.runs == 0, "a foreground catch-up needs no background time")
  }

  @Test func withoutASessionTheLifecycleHooksDoNothing() async throws {
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }

    await device.runtime.sceneDidEnterBackground()
    await device.runtime.sceneDidBecomeActive()

    #expect(device.backgroundTime.runs == 0)
    #expect(await device.runtime.status() == .off)
  }

  @Test func theLastSuccessfulSyncOutlivesTheSessionAndDeletionClearsIt() async throws {
    let server = FakePodcastCloudServer()
    let lastSync = MemoryLastSync()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring(), lastSync: lastSync)
    defer { device.running.cancel() }
    #expect(await device.runtime.lastSuccessfulSync() == nil, "Never, before any sync")

    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    let first = try #require(await device.runtime.lastSuccessfulSync())
    #expect(first == server.now)

    server.advance(by: 60)
    try await device.runtime.syncNow()
    #expect(await device.runtime.lastSuccessfulSync() == server.now)
    #expect(lastSync.load() == server.now, "kept for the next launch")

    // A relaunch reads the stored time before its own session has fetched anything.
    let relaunched = try Device(
      server: server, keyring: SharedPodcastCloudKeyring(), destinationReady: false, lastSync: lastSync)
    defer { relaunched.running.cancel() }
    #expect(await relaunched.runtime.lastSuccessfulSync() == server.now)

    try await device.runtime.deleteCloudData()
    #expect(await device.runtime.lastSuccessfulSync() == nil)
  }

  @Test func theLastSyncStoreRoundTripsThroughUserDefaults() throws {
    let suite = "PodcastCloudLastSyncTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = UserDefaultsPodcastCloudLastSyncStore(defaults: defaults)
    #expect(store.load() == nil)
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    store.save(date)
    #expect(UserDefaultsPodcastCloudLastSyncStore(defaults: defaults).load() == date)
    store.save(nil)
    #expect(store.load() == nil)
  }

  // MARK: - Account notices

  private struct Witnessed {
    let device: Device
    let server: FakePodcastCloudServer
    let sessions: PodcastCloudCoordinatorWitness
  }

  private func witnessedDevice() async throws -> Witnessed {
    let server = FakePodcastCloudServer()
    let sessions = PodcastCloudCoordinatorWitness()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring(), sessions: sessions)
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(device.epochs.load().epoch == 1)
    return Witnessed(device: device, server: server, sessions: sessions)
  }

  /// The platform posts an account change for reasons other than a change of account. Restarting
  /// for each one downloaded everything again and left the last session's records behind.
  @Test func aNoticeForTheSameAccountKeepsTheSession() async throws {
    let subject = try await witnessedDevice()
    let device = subject.device
    defer { device.running.cancel() }

    for _ in 0..<3 { await device.runtime.accountDidChange() }

    #expect(subject.sessions.started == 1)
    #expect(device.epochs.load() == .init(epoch: 1, lastUserRecordID: "_user", bumpPending: false))
    #expect(await device.runtime.status() == .upToDate)
    try await device.subscribe()
    try await device.runtime.syncNow()
    #expect(subject.server.records.keys.contains { $0.hasPrefix("v1.sub.") }, "the session still sends")
  }

  @Test func noticesDuringTheFirstStartDoNotStartItAgain() async throws {
    let sessions = PodcastCloudCoordinatorWitness()
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring(), sessions: sessions)
    defer { device.running.cancel() }
    device.account.reads.hold()
    #expect(device.consent.grant())
    #expect(try await Self.eventually { device.account.reads.parkedCount == 1 })

    for _ in 0..<3 { await device.runtime.accountDidChange() }
    device.account.reads.release()

    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(sessions.started == 1)
    #expect(device.epochs.load().epoch == 1)
  }

  @Test func signingOutAndBackInOpensANewNamespace() async throws {
    let subject = try await witnessedDevice()
    let device = subject.device
    defer { device.running.cancel() }

    device.account.set(.noAccount)
    await device.runtime.accountDidChange()
    #expect(try await Self.eventually { await device.runtime.status() == .accountUnavailable })

    device.account.set(.available(userRecordID: "_user"))
    await device.runtime.accountDidChange()
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(device.epochs.load().epoch == 2)
  }

  /// The engine can see a sign-out that is over by the time the account is read. That session has
  /// already fenced itself off, so the same account must still get a new one, whether a notice
  /// arrives or the listener just comes back to the app.
  @Test(arguments: [false, true])
  func aSignOutOnlyTheEngineSawStillStartsAgain(noticed: Bool) async throws {
    let subject = try await witnessedDevice()
    let device = subject.device
    defer { device.running.cancel() }
    await subject.sessions.current?.handle(.accountChanged(.signOut))
    #expect(await device.runtime.status() == .accountUnavailable)

    if noticed { await device.runtime.accountDidChange() } else { await device.runtime.sceneDidBecomeActive() }

    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(subject.sessions.started == 2)
    #expect(device.epochs.load().epoch == 2)
  }

  @Test func aNoticeOfADifferentAccountTurnsSyncOff() async throws {
    let subject = try await witnessedDevice()
    let device = subject.device
    defer { device.running.cancel() }
    try await device.subscribe()
    let saves = subject.server.saveCount

    device.account.set(.available(userRecordID: "_other"))
    await device.runtime.accountDidChange()

    #expect(try await Self.eventually { device.consent.hasConsent() == false })
    #expect(try await Self.eventually { await device.runtime.isRunning == false })
    #expect(subject.server.saveCount == saves, "nothing reached the other account")
  }

  /// The notice of a switch usually lands while a start is already reading the new account. The
  /// refused start must not be followed by one that has forgotten there was another account.
  @Test func aSwitchNoticedDuringTheStartUploadsNothing() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(
      server: server, keyring: SharedPodcastCloudKeyring(), account: .available(userRecordID: "_other"),
      epochs: PodcastCloudAccountEpochState(epoch: 3, lastUserRecordID: "_user", bumpPending: false))
    defer { device.running.cancel() }
    try await device.subscribe()
    #expect(try await Self.eventually { await device.runtime.reconciledConsentCount == 1 })
    device.account.reads.hold()
    #expect(device.consent.grant())
    #expect(try await Self.eventually { device.account.reads.parkedCount == 1 })

    await device.runtime.accountDidChange()
    device.account.reads.release()

    // Off, on, then off again: the last is handled only once the start, and anything it led to, is over.
    #expect(try await Self.eventually { await device.runtime.reconciledConsentCount == 3 })
    #expect(device.consent.hasConsent() == false)
    #expect(await device.runtime.isRunning == false)
    #expect(server.saveCount == 0, "nothing reached the other account")
    #expect(server.zoneExists == false)
  }

  /// Consent turned off and on again during a start waits in the queue. If the account then turns
  /// out to be a different one, that earlier "on" was for the old account and must not start sync.
  @Test func consentGivenBeforeASwitchDoesNotCarryOver() async throws {
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    #expect(try await Self.eventually { await device.runtime.reconciledConsentCount == 1 })
    device.engineMaking.hold()
    #expect(device.consent.grant())
    #expect(try await Self.eventually { device.engineMaking.parkedCount == 1 })

    device.consent.revoke()
    #expect(device.consent.grant())
    device.account.set(.available(userRecordID: "_other"))
    await device.runtime.accountDidChange()
    device.engineMaking.release()

    // Off, on, off, on, then off for the switch.
    #expect(try await Self.eventually { await device.runtime.reconciledConsentCount == 5 })
    #expect(await device.runtime.isRunning == false)
    #expect(device.epochs.load().lastUserRecordID == nil, "no session was opened for the other account")
  }

  /// A start made by anything but the consent loop is not awaited by it, so consent can go while
  /// that start is still making its engine.
  @Test func withdrawingConsentDuringAStartLeavesNoSession() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(
      server: server, keyring: SharedPodcastCloudKeyring(), anchor: FakePodcastCloudInstallationAnchor(readsFail: true))
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.lastReconciledConsent == true })
    device.anchor.setReadsFail(false)
    device.engineMaking.hold()
    let start = Task { await device.runtime.sceneDidBecomeActive() }
    #expect(try await Self.eventually { device.engineMaking.parkedCount == 1 })

    device.consent.revoke()
    #expect(try await Self.eventually { await device.runtime.lastReconciledConsent == false })
    device.engineMaking.release()
    await start.value

    #expect(await device.runtime.isRunning == false)
    #expect(server.saveCount == 0)
  }

  /// A resumed session that could not reach the account's key cannot name a record, so its edits
  /// wait. Coming back to the app, or Try Again, fetches the key and sends them.
  @Test(arguments: [false, true])
  func aSessionThatStartedWithoutTheKeyRecovers(tryAgain: Bool) async throws {
    let server = FakePodcastCloudServer()
    let keyring = SharedPodcastCloudKeyring()
    let first = try Device(server: server, keyring: keyring)
    #expect(first.consent.grant())
    #expect(try await Self.eventually { await first.runtime.status() == .upToDate })
    first.running.cancel()
    await first.running.value

    await keyring.setReachable(false)
    let device = try Device(
      database: first.database, server: server, keyring: keyring, epochs: first.epochs.load(), anchor: first.anchor)
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.lastReconciledConsent == true })
    try await device.subscribe()
    await keyring.setReachable(true)

    if tryAgain { try await device.runtime.syncNow() } else { await device.runtime.sceneDidBecomeActive() }

    #expect(server.records.keys.contains { $0.hasPrefix("v1.sub.") }, "the edit was sent")
    #expect(await device.runtime.status() == .upToDate)
  }

  /// Two passes over one first download would each stop and replace the engine.
  @Test func aFirstDownloadUnderWayIsNotStartedTwice() async throws {
    let keyring = SharedPodcastCloudKeyring()
    let device = try Device(server: FakePodcastCloudServer(), keyring: keyring)
    defer { device.running.cancel() }
    keyring.fetches.hold()
    #expect(device.consent.grant())
    #expect(try await Self.eventually { keyring.fetches.parkedCount == 1 })

    let returned = Locked(0)
    let attempts = [
      Task {
        try? await device.runtime.syncNow()
        returned.withValue { $0 += 1 }
      },
      Task {
        await device.runtime.sceneDidBecomeActive()
        returned.withValue { $0 += 1 }
      },
    ]
    #expect(try await Self.eventually { returned.value == 2 || keyring.fetches.parkedCount > 1 })
    #expect(keyring.fetches.parkedCount == 1)

    keyring.fetches.release()
    for attempt in attempts { await attempt.value }
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
  }

  @Test func becomingActiveRetriesASessionThatFailedToEnable() async throws {
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    device.network.startFails = true
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .interrupted })

    device.network.startFails = false
    await device.runtime.sceneDidBecomeActive()

    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
  }

  /// An account that cannot be read might be a different one, so the session stops. The same
  /// account then resumes where it was; a different one is still caught.
  @Test(arguments: ["_user", "_other"])
  func anUnreadableAccountStopsTheSessionUntilItReadsAgain(returning: String) async throws {
    let subject = try await witnessedDevice()
    let device = subject.device
    defer { device.running.cancel() }
    device.account.set(.unknown)
    await device.runtime.accountDidChange()
    #expect(try await Self.eventually { await device.runtime.status() == .waiting(until: nil) })
    #expect(await device.runtime.isRunning == false)

    device.account.set(.available(userRecordID: returning))
    await device.runtime.sceneDidBecomeActive()

    if returning == "_user" {
      #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
      #expect(device.epochs.load().epoch == 1)
    } else {
      #expect(try await Self.eventually { device.consent.hasConsent() == false })
      #expect(await device.runtime.isRunning == false)
    }
  }

  /// A first download that stopped short is tried again when the listener comes back, without
  /// needing the account to change or the app to be relaunched.
  @Test(arguments: [PodcastCloudNetworkSwitch.Reach.offline, .zoneFetchFails])
  func becomingActiveRetriesAFirstDownloadThatStoppedShort(reach: PodcastCloudNetworkSwitch.Reach) async throws {
    let sessions = PodcastCloudCoordinatorWitness()
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring(), sessions: sessions)
    defer { device.running.cancel() }
    device.network.set(reach)
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.lastReconciledConsent == true })
    #expect(await device.runtime.status() != .upToDate)

    device.network.set(.online)
    await device.runtime.sceneDidBecomeActive()

    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    #expect(sessions.started == 1)
  }

  @Test func deletingICloudDataTurnsSyncOffOnThisDevice() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })

    try await device.runtime.deleteCloudData()
    #expect(server.zoneExists == false)
    #expect(device.consent.hasConsent() == false)
    #expect(await device.runtime.status() == .off)
  }

  /// J7 end to end: the lost zone stops sync, and only the explicit recovery recreates it.
  @Test func recoveringFromALostZoneRecreatesItAndResumesSync() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    try await device.subscribe()
    try await device.runtime.syncNow()
    #expect(server.records.isEmpty == false)

    server.deleteZoneAsUser()
    try? await device.runtime.syncNow()
    #expect(await device.runtime.status() == .zoneLost(.userDeletedZone))
    #expect(server.zoneExists == false, "the zone is never recreated without the listener")

    try await device.runtime.recoverFromZoneLoss()
    #expect(server.zoneExists)
    #expect(await device.runtime.status() == .upToDate)
    _ = try await RSSFeedStore(database: device.database).subscribe(
      feedURL: URL(string: "https://example.com/another.xml")!, title: "Another", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: server.now)
    try await device.runtime.syncNow()
    #expect(server.records.isEmpty == false, "an edit made after the recovery reaches the new zone")
  }

  @Test func repairingTheClockLetsLocalEditsReachICloudAgain() async throws {
    let (a, b, server) = try await runningPair()
    defer {
      a.running.cancel()
      b.running.cancel()
    }
    let farAhead = Int64(server.now.timeIntervalSince1970 * 1000) + 10 * 86_400_000
    try await a.database.writeAsync { db in
      try db.execute(
        sql: "UPDATE podcastCloudInstallation SET physicalMilliseconds = ? WHERE id = 1",
        arguments: [farAhead])
    }
    try await b.subscribe()
    try await b.runtime.syncNow()
    try await a.runtime.syncNow()
    #expect(await a.runtime.status() == .clockRepairRequired)

    try await a.runtime.repairClock()
    #expect(await a.runtime.status() == .upToDate)

    let saves = server.saveCount
    _ = try await RSSFeedStore(database: a.database).subscribe(
      feedURL: URL(string: "https://example.com/another.xml")!, title: "Another", author: nil,
      synopsis: nil, artworkURL: nil, subscribedAt: server.now)
    try await a.runtime.syncNow()
    #expect(server.saveCount > saves, "an edit made after the repair is stamped and sent")
    #expect(await a.runtime.status() == .upToDate)
  }

  @Test func withoutASessionNeitherRecoveryRuns() async throws {
    let device = try Device(server: FakePodcastCloudServer(), keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    await #expect(throws: PodcastCloudSyncCoordinatorError.notEnabled) {
      try await device.runtime.recoverFromZoneLoss()
    }
    await #expect(throws: PodcastCloudSyncCoordinatorError.notEnabled) {
      try await device.runtime.repairClock()
    }
  }

  @Test func theRelayFollowsTheSession() async throws {
    let server = FakePodcastCloudServer()
    let device = try Device(server: server, keyring: SharedPodcastCloudKeyring())
    defer { device.running.cancel() }
    #expect(device.consent.grant())
    #expect(try await Self.eventually { await device.runtime.status() == .upToDate })
    // Resolution against a feed that does not exist is a harmless no-op; what matters is that
    // the relay reaches a live coordinator and survives the session ending.
    await device.relay.feedRefreshCommitted(feedId: 1)
    device.consent.revoke()
    #expect(try await Self.eventually { await device.runtime.isRunning == false })
    await device.relay.feedRefreshCommitted(feedId: 1)
  }

  // MARK: - The runtime's active-episode provider reaches the coordinator

  /// End-to-end through `PodcastCloudSyncRuntime.init(cloudPlayback:)`, not just through the
  /// coordinator directly (`PodcastCloudEntitySyncTests` covers that): B reports its own episode as
  /// playing, and its unsent tick survives A's later reset of the same episode.
  @Test func theActiveEpisodeProviderProtectsUnsentListeningThroughTheRuntime() async throws {
    let server = FakePodcastCloudServer()
    let keyring = SharedPodcastCloudKeyring()
    let a = try Device(server: server, keyring: keyring)
    let playing = Locked<PodcastCloudPlayback>(.idle)
    let b = try Device(server: server, keyring: keyring, cloudPlayback: { playing.value })
    defer {
      a.running.cancel()
      b.running.cancel()
    }
    #expect(a.consent.grant() && b.consent.grant())
    #expect(try await Self.eventually { await a.runtime.status() == .upToDate })
    #expect(try await Self.eventually { await b.runtime.status() == .upToDate })

    try await a.subscribe()
    let aEpisode = try await a.addEpisode()
    try await a.runtime.syncNow()
    try await b.runtime.syncNow()
    #expect(try await b.feedCount() == 1, "B follows the show A followed")
    // B's own local copy of the feed's episode, matched to A's by identity key, not row id.
    let bEpisode = try await b.addEpisode()

    let aStore = RSSEpisodeStateStore(database: a.database)
    _ = try await aStore.recordTick(
      episodeId: aEpisode, position: 100, finished: false, capturedSequence: 0, now: server.now)
    try await a.runtime.syncNow()
    try await b.runtime.syncNow()
    #expect(try await b.state(bEpisode)?.position == 100)

    // B is playing the episode right now, with nothing dirty since that last fetch.
    playing.value = .playing(bEpisode)

    server.advance(by: 10)
    _ = try await aStore.resetProgress(episodeId: aEpisode, now: server.now)
    try await a.runtime.syncNow()
    try await b.runtime.syncNow()

    #expect(
      try await b.state(bEpisode)?.position == 100,
      "the runtime's provider reached the coordinator and protected B's listening")

    try await b.runtime.syncNow()
    try await a.runtime.syncNow()
    #expect(try await a.state(aEpisode)?.position == 100, "the fleet converges on B's protected value")
  }

  // MARK: - Policy

  @Test func theFirstStartOpensEpochOne() {
    let (decision, next) = PodcastCloudAccountPolicy.decide(
      .available(userRecordID: "u"), stored: .initial)
    #expect(decision == .start(epoch: 1, userRecordID: "u"))
    #expect(next == PodcastCloudAccountEpochState(epoch: 1, lastUserRecordID: "u", bumpPending: false))
  }

  @Test func aRelaunchOnTheSameAccountKeepsItsEpoch() {
    let stored = PodcastCloudAccountEpochState(epoch: 5, lastUserRecordID: "u", bumpPending: false)
    let (decision, next) = PodcastCloudAccountPolicy.decide(.available(userRecordID: "u"), stored: stored)
    #expect(decision == .start(epoch: 5, userRecordID: "u"))
    #expect(next == stored)
  }

  @Test func signingOutListensAndSigningBackInOpensANewEpoch() {
    let stored = PodcastCloudAccountEpochState(epoch: 5, lastUserRecordID: "u", bumpPending: false)
    let (signedOut, afterSignOut) = PodcastCloudAccountPolicy.decide(.noAccount, stored: stored)
    #expect(signedOut == .start(epoch: 5, userRecordID: nil))
    #expect(afterSignOut.bumpPending)
    let (back, _) = PodcastCloudAccountPolicy.decide(.available(userRecordID: "u"), stored: afterSignOut)
    #expect(back == .start(epoch: 6, userRecordID: "u"))
    let (other, afterOther) = PodcastCloudAccountPolicy.decide(.available(userRecordID: "v"), stored: afterSignOut)
    #expect(other == .accountSwitched)
    #expect(afterOther.lastUserRecordID == nil)
  }

  @Test func anUnknownAccountChangesNothing() {
    let stored = PodcastCloudAccountEpochState(epoch: 2, lastUserRecordID: "u", bumpPending: true)
    let (decision, next) = PodcastCloudAccountPolicy.decide(.unknown, stored: stored)
    #expect(decision == .wait)
    #expect(next == stored)
  }

  @Test func theEpochStoreRoundTripsThroughUserDefaults() throws {
    let suite = "PodcastCloudSyncRuntimeTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = UserDefaultsPodcastCloudAccountEpochStore(defaults: defaults)
    #expect(store.load() == .initial)
    let state = PodcastCloudAccountEpochState(epoch: 7, lastUserRecordID: "u", bumpPending: true)
    store.save(state)
    #expect(UserDefaultsPodcastCloudAccountEpochStore(defaults: defaults).load() == state)
  }
}
