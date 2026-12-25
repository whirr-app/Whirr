import AppModel
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import TestSupport
import Testing
import WidgetProtocol

@testable import Whirr

/// The widget runtime's composition boundaries. Each test injects its own runtime over a temporary
/// application-support directory, which also stands in for the App Group container.
@MainActor
@Suite("Widget composition", .serialized)
struct WidgetCompositionTests {
  @Test("an authenticated graph binds the widgets with no Watch runtime composed")
  func widgetsBindIndependentlyOfTheWatch() throws {
    let harness = try Harness()
    let composition = try harness.compose(mode: .runtime, database: Self.authenticatedDatabase())

    #expect(composition.watchCataloguePublisher == nil)
    let publisher = try #require(composition.widgetSnapshotPublisher)
    #expect(harness.runtime.publisher === publisher)
  }

  @Test("logout signs the widgets out, and the setup graph that follows leaves them signed out")
  func logoutSignsTheWidgetsOut() async throws {
    let harness = try Harness()
    let database = try Self.authenticatedDatabase()
    let signedIn = try harness.compose(mode: .runtime, database: database)
    #expect(signedIn.widgetSnapshotPublisher != nil)

    await signedIn.logoutPreflight.prepareForLogout()

    #expect(harness.runtime.publisher == nil)
    #expect(harness.store.readSnapshot()?.accountStamp == nil)
    #expect(harness.store.readSnapshot() != nil, "a signed-out file, not a missing one")
    let reloads = harness.reloads.value

    try AccountDAO(database: database).delete()
    let setup = try harness.compose(mode: .automatic, database: database)

    #expect(setup.environment.composition == .setup)
    #expect(setup.widgetSnapshotPublisher == nil)
    #expect(harness.reloads.value == reloads, "already signed out: nothing to redraw")
  }

  @Test("logout with the flag republishes the device binding the podcasts-only graph binds")
  func logoutWithTheFlagRepublishesADeviceBinding() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let harness = try Harness()
    let database = try Self.authenticatedDatabase()
    let signedIn = try harness.compose(mode: .runtime, database: database)
    let accountStamp = try #require(signedIn.widgetSnapshotPublisher?.stamp)

    await signedIn.logoutPreflight.prepareForLogout()
    #expect(harness.store.readSnapshot()?.accountStamp == nil)

    try AccountDAO(database: database).delete()
    let mode = try harness.compose(
      mode: .automatic, database: database, accountState: Self.podcastsOnly)

    #expect(mode.environment.composition == .podcastsOnly)
    let publisher = try #require(mode.widgetSnapshotPublisher)
    #expect(publisher.stamp != accountStamp)
    #expect(
      await waitUntil("the device binding republished") {
        harness.store.readSnapshot()?.accountStamp == publisher.stamp
      })
    #expect(harness.store.readSnapshot()?.skipBackSeconds != nil)
  }

  @Test("podcasts-only publishes a device-stamped snapshot, and setup signs it out")
  func podcastsOnlyPublishesADeviceStamp() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let harness = try Harness()
    let composition = try harness.compose(
      mode: .automatic, database: try AppDatabase.inMemory(), accountState: Self.podcastsOnly)

    #expect(composition.environment.composition == .podcastsOnly)
    let publisher = try #require(composition.widgetSnapshotPublisher)
    #expect(
      await waitUntil("the device snapshot published") {
        harness.store.readSnapshot()?.accountStamp != nil
      })
    let snapshot = try #require(harness.store.readSnapshot())
    #expect(snapshot.accountStamp == publisher.stamp)
    #expect(snapshot.skipBackSeconds != nil, "a stamped snapshot always carries the skip interval")

    let setup = try harness.compose(mode: .automatic, database: try AppDatabase.inMemory())

    #expect(setup.environment.composition == .setup)
    #expect(setup.widgetSnapshotPublisher == nil)
    #expect(harness.store.readSnapshot()?.accountStamp == nil)
    #expect(harness.store.readTokenMap() == nil)
  }

  @Test("the device stamp is stable, distinct from an account's, and each replaces the other")
  func deviceStampIsStableAndDistinctFromAnAccount() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let harness = try Harness()
    let database = try AppDatabase.inMemory()

    let first = try harness.compose(
      mode: .automatic, database: database, accountState: Self.podcastsOnly)
    let firstStamp = try #require(first.widgetSnapshotPublisher?.stamp)
    let second = try harness.compose(
      mode: .automatic, database: database, accountState: Self.podcastsOnly)
    let secondStamp = try #require(second.widgetSnapshotPublisher?.stamp)
    #expect(secondStamp == firstStamp)
    #expect(
      await waitUntil("the device map is written") {
        harness.store.readTokenMap()?.belongs(to: firstStamp) == true
      })

    // Device -> account: the stamp mismatch clears the device's map before the account publishes.
    let account = try harness.compose(mode: .runtime, database: Self.authenticatedDatabase())
    let accountStamp = try #require(account.widgetSnapshotPublisher?.stamp)
    #expect(accountStamp != firstStamp)
    #expect(accountStamp.accountIdentityHash != firstStamp.accountIdentityHash)
    #expect(accountStamp.serverIdentityHash != firstStamp.serverIdentityHash)
    #expect(harness.store.readTokenMap() == nil)
    #expect(
      await waitUntil("the account map is written") {
        harness.store.readTokenMap()?.belongs(to: accountStamp) == true
      })

    // Account -> device: the same mismatch clears the account's map.
    let again = try harness.compose(
      mode: .automatic, database: database, accountState: Self.podcastsOnly)
    let againStamp = try #require(again.widgetSnapshotPublisher?.stamp)
    #expect(againStamp == firstStamp)
    #expect(harness.store.readTokenMap() == nil)
    #expect(
      await waitUntil("the device map is rewritten") {
        harness.store.readTokenMap()?.belongs(to: firstStamp) == true
      })
  }

  @Test("an unreadable device identity binds nothing and writes nothing")
  func unreadableDeviceIdentityDoesNotBind() throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let harness = try Harness(deviceIdentity: UnreadableDeviceIdentity())
    let composition = try harness.compose(
      mode: .automatic, database: try AppDatabase.inMemory(), accountState: Self.podcastsOnly)

    #expect(composition.environment.composition == .podcastsOnly)
    #expect(composition.widgetSnapshotPublisher == nil)
    #expect(harness.runtime.publisher == nil)
    #expect(harness.store.readSnapshot() == nil, "the last publication is left alone")
  }

  @Test("a graph composed without a widget runtime binds nothing")
  func compositionCanOmitTheWidgetRuntime() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "whirr-widget-composition-\(UUID().uuidString)", isDirectory: true)
    let composition = RootComposition(
      hardware: PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering()),
      mode: .runtime, database: try Self.authenticatedDatabase(),
      applicationSupportDirectory: directory, watchCompanionRuntime: nil)

    #expect(composition.widgetSnapshotPublisher == nil)
  }

  private static var podcastsOnly: AccountLaunchState {
    AccountLaunchState(account: nil, removalIsPending: false, podcastsOnlyModeEnabled: true)
  }

  private static func authenticatedDatabase() throws -> AppDatabase {
    let database = try AppDatabase.inMemory()
    _ = try AccountDAO(database: database).save(
      AccountRecord(
        clientUUID: "widget-composition",
        serverBaseURL: "https://widget-composition.invalid",
        serverUserId: "widget-composition-user",
        serverVersion: "2.35.1",
        defaultLibraryId: "widget-composition-library"))
    return database
  }
}

@MainActor
private final class ReloadCounter {
  var value = 0
}

/// A token the real `KeychainDeviceInstallIdentity` would read, injected because the unsigned test
/// host has no readable Keychain item.
private struct FixedDeviceIdentity: DeviceInstallIdentity {
  let token: String
  func currentToken() -> DeviceInstallTokenRead { .token(token) }
}

/// The shape of a read before first unlock, or on an unsigned host.
private struct UnreadableDeviceIdentity: DeviceInstallIdentity {
  func currentToken() -> DeviceInstallTokenRead { .unreadable }
}

@MainActor
private final class Harness {
  let directory: URL
  let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())
  let reloads = ReloadCounter()
  let runtime: WidgetRuntime
  let deviceIdentity: any DeviceInstallIdentity

  var store: WidgetFileStore { WidgetFileStore.production(applicationSupportDirectory: directory) }

  init(
    deviceIdentity: any DeviceInstallIdentity = FixedDeviceIdentity(token: "device-install-token")
  ) throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "whirr-widget-composition-\(UUID().uuidString)", isDirectory: true)
    self.deviceIdentity = deviceIdentity
    let reloads = reloads
    runtime = WidgetRuntime(
      store: { WidgetFileStore.production(applicationSupportDirectory: $0) },
      reloadTimelines: { reloads.value += 1 })
  }

  deinit {
    try? FileManager.default.removeItem(at: directory)
  }

  func compose(
    mode: AppEnvironment.Mode, database: AppDatabase, accountState: AccountLaunchState? = nil
  ) throws -> RootComposition {
    RootComposition(
      hardware: hardware, mode: mode, database: database, accountState: accountState,
      applicationSupportDirectory: directory, watchCompanionRuntime: nil, widgetRuntime: runtime,
      deviceInstallIdentity: deviceIdentity)
  }
}
