import ABSApi
import AppModel
import Foundation
import Observation
import Persistence
import SyncEngine
import TestSupport
import Testing
import UIKit

@testable import Whirr

/// `AppRuntime` is the one owner of the current `RootComposition` for every entry point: the phone
/// scene, App Intents, the Watch and CarPlay. Each test injects a factory that builds the real
/// graph against an isolated in-memory store, a temporary storage root and a fake remote-command
/// centre, as `RootCompositionTests` does.
@MainActor
@Suite("App runtime", .serialized)
struct AppRuntimeTests {

  @Test("the launch graph is composed once, on first use, in automatic mode")
  func launchGraphIsComposedOnceOnFirstUse() {
    let factory = Factory()
    let runtime = factory.runtime()

    #expect(runtime.current == nil)
    #expect(factory.modes.isEmpty)

    let first = runtime.composition
    let second = runtime.composition

    #expect(first === second)
    #expect(runtime.current === first)
    #expect(factory.modes == [.automatic])
  }

  @Test("composing the launch graph publishes no observable change")
  func composingLaunchGraphPublishesNoChange() {
    let runtime = Factory().runtime()
    let changed = Flag()
    withObservationTracking {
      _ = runtime.current
    } onChange: {
      changed.set()
    }

    // The first reader can be a view body, so reading must not invalidate itself.
    _ = runtime.composition

    #expect(changed.isSet == false)
    #expect(runtime.generation == 0)
  }

  @Test("a headless entry before the first unlock composes nothing, and a later one starts")
  func headlessEntryWaitsForStorage() {
    let factory = Factory()
    let storage = Storage(isAvailable: false)
    let runtime = factory.runtime(bootstrap: { storage.isAvailable ? factory.ready() : .storageUnavailable })

    #expect(runtime.prepare() == nil)
    #expect(factory.modes.isEmpty)
    #expect(runtime.current == nil)

    storage.isAvailable = true
    let started = runtime.prepare()

    #expect(started != nil)
    #expect(started === runtime.current)
    #expect(factory.modes == [.automatic])
  }

  @Test("a headless entry returns the graph a scene already composed, whatever storage says")
  func headlessEntryReusesComposedGraph() {
    let factory = Factory()
    let storage = Storage(isAvailable: true)
    let runtime = factory.runtime(bootstrap: { storage.isAvailable ? factory.ready() : .storageUnavailable })
    let composed = runtime.composition

    storage.isAvailable = false

    #expect(runtime.prepare() === composed)
    #expect(factory.modes == [.automatic])
  }

  @Test("connecting from podcasts-only preserves playback until logout")
  func loginKeepsPlaybackOwner() throws {
    let factory = Factory()
    let runtime = factory.runtime(bootstrap: { factory.ready(podcastsOnlyModeEnabled: true) })
    let original = runtime.composition.root.playback
    let accounts = AccountDAO(database: factory.database)
    var account = try accounts.save(
      AccountRecord(
        clientUUID: UUID().uuidString, serverBaseURL: "https://first.invalid",
        serverUserId: "listener", serverVersion: "2.35.1"))
    runtime.rebuild()
    let backend = try #require(runtime.composition.environment.runtimePlayback?.accountCoordinator)
    #expect(runtime.composition.root.playback === original)
    account.serverBaseURL = "https://second.invalid"
    _ = try accounts.save(account)
    runtime.rebuild(keepingPreparedArtwork: true, keepingNavigation: true)
    #expect(runtime.composition.environment.runtimePlayback?.accountCoordinator === backend)
    #expect(runtime.composition.root.playback === original)
    #expect(original.phase == .idle)
    runtime.resetAfterLogout()
    #expect(runtime.composition.root.playback !== original)
  }

  @Test("a different user cannot inherit playback even when keeping navigation")
  func accountChangeRetiresPlayback() throws {
    let factory = Factory()
    let accounts = AccountDAO(database: factory.database)
    var account = try accounts.save(
      AccountRecord(
        clientUUID: UUID().uuidString, serverBaseURL: "https://account.invalid",
        serverUserId: "first", serverVersion: "2.35.1"))
    let runtime = factory.runtime()
    runtime.rebuild()
    let original = runtime.composition.root.playback
    account.serverUserId = "second"
    _ = try accounts.save(account)
    runtime.rebuild(keepingNavigation: true)
    #expect(original.isQuiescedForLogout)
    #expect(runtime.composition.root.playback !== original)
    #expect(runtime.composition.root.playback.loadedItemID == nil)
  }

  @Test("a rebuild replaces the graph with a runtime one and invalidates its readers")
  func rebuildReplacesGraph() {
    let factory = Factory()
    let runtime = factory.runtime()
    let launch = runtime.composition
    launch.root.navigation.section = .podcasts
    let changed = Flag()
    withObservationTracking {
      _ = runtime.composition
    } onChange: {
      changed.set()
    }

    runtime.rebuild()

    #expect(factory.modes == [.automatic, .runtime])
    #expect(runtime.composition !== launch)
    #expect(runtime.generation == 1)
    #expect(changed.isSet)
    // An account boundary starts the new graph on Home.
    #expect(runtime.composition.root.navigation.section == .home)
  }

  @Test("a rebuild that keeps navigation adopts the outgoing graph's location")
  func rebuildKeepingNavigationAdoptsLocation() {
    let runtime = Factory().runtime()
    runtime.composition.root.navigation.section = .podcasts

    runtime.rebuild(keepingPreparedArtwork: true, keepingNavigation: true)

    #expect(runtime.composition.root.navigation.section == .podcasts)
  }

  @Test("a rebuild that keeps navigation keeps a dismissed offline prompt dismissed")
  func rebuildKeepingNavigationKeepsOfflinePromptDismissal() {
    let runtime = Factory().runtime()
    Self.dismissOfflinePrompt(in: runtime)

    runtime.rebuild(keepingPreparedArtwork: true, keepingNavigation: true)
    runtime.composition.root.offlinePrompt.observe(Self.noNetworkPath)

    #expect(runtime.composition.root.offlinePrompt.isDismissedForOpenOutage)
  }

  @Test("an account-boundary rebuild does not carry the offline prompt's dismissal")
  func accountRebuildDropsOfflinePromptDismissal() {
    let runtime = Factory().runtime()
    Self.dismissOfflinePrompt(in: runtime)

    runtime.rebuild()
    runtime.composition.root.offlinePrompt.observe(Self.noNetworkPath)

    #expect(runtime.composition.root.offlinePrompt.isDismissedForOpenOutage == false)
  }

  @Test("a logout resets the outgoing graph and replaces it with an automatic one")
  func logoutReplacesGraph() {
    let factory = Factory()
    let runtime = factory.runtime()
    let launch = runtime.composition
    launch.root.navigation.section = .podcasts

    runtime.resetAfterLogout()

    #expect(factory.modes == [.automatic, .automatic])
    #expect(runtime.composition !== launch)
    #expect(runtime.generation == 1)
    #expect(launch.root.navigation.section == .home)
  }

  @Test("entering podcasts-only writes the flag and installs the mode's graph with no account")
  func enterPodcastsOnlyLandsInTheMode() throws {
    PodcastBackgroundRefreshHardware.cachedServices = nil
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let factory = Factory()
    let runtime = factory.runtime(setPodcastsOnlyModeEnabled: { [factory] in
      factory.podcastsOnlyModeEnabled = true
    })
    let setup = runtime.composition
    #expect(setup.environment.composition == .setup)

    #expect(runtime.enterPodcastsOnly(from: setup.root.setupFlow))
    #expect(!runtime.enterPodcastsOnly(from: setup.root.setupFlow))

    #expect(factory.podcastsOnlyModeEnabled)
    #expect(factory.modes == [.automatic, .automatic])
    #expect(runtime.composition !== setup)
    #expect(runtime.generation == 1)
    #expect(runtime.composition.environment.composition == .podcastsOnly)
    #expect(runtime.composition.root.navigation.presentation == .podcastsOnly)
    #expect(try AccountDAO(database: factory.database).fetch() == nil)
  }

  @Test("a delayed podcast action cannot replace a newer setup graph")
  func rejectsStaleSetup() {
    let factory = Factory()
    let runtime = factory.runtime(setPodcastsOnlyModeEnabled: { factory.podcastsOnlyModeEnabled = true })
    let old = runtime.composition.root.setupFlow
    runtime.resetAfterLogout()
    #expect(!runtime.enterPodcastsOnly(from: old))
    #expect(!factory.podcastsOnlyModeEnabled)
    #expect(runtime.generation == 1)
  }

  @Test("signing in keeps the podcasts-only flag so a later logout returns to the mode")
  func signInKeepsThePodcastsOnlyFlag() {
    PodcastBackgroundRefreshHardware.cachedServices = nil
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let factory = Factory()
    let runtime = factory.runtime(setPodcastsOnlyModeEnabled: { [factory] in
      factory.podcastsOnlyModeEnabled = true
    })
    #expect(runtime.enterPodcastsOnly(from: runtime.composition.root.setupFlow))

    runtime.rebuild()

    #expect(runtime.composition.environment.composition == .runtime)
    #expect(runtime.composition.environment.dependencies.isPodcastsOnlyModeEnabled)
    #expect(factory.podcastsOnlyModeEnabled)

    runtime.resetAfterLogout()

    #expect(runtime.composition.environment.composition == .podcastsOnly)
  }

  @Test("logout lands in the mode with the flag set and in setup without it")
  func logoutLandsByTheFlag() {
    PodcastBackgroundRefreshHardware.cachedServices = nil
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let flagged = Factory()
    flagged.podcastsOnlyModeEnabled = true
    let flaggedRuntime = flagged.runtime()
    flaggedRuntime.rebuild()

    flaggedRuntime.resetAfterLogout()

    #expect(flaggedRuntime.composition.environment.composition == .podcastsOnly)

    let unflagged = Factory()
    let unflaggedRuntime = unflagged.runtime()
    unflaggedRuntime.rebuild()

    unflaggedRuntime.resetAfterLogout()

    #expect(unflaggedRuntime.composition.environment.composition == .setup)
  }

  @Test("a rebuild tears down an outgoing download coordinator that its successor replaces")
  func rebuildTearsDownReplacedDownloads() async throws {
    PodcastBackgroundRefreshHardware.cachedServices = nil
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let runtime = Factory().runtime()
    runtime.rebuild()
    let outgoing = try #require(runtime.composition.environment.downloadCoordinator)

    // A setup graph has no download spine, so the incoming coordinator is provably a different one.
    runtime.resetAfterLogout()

    #expect(await waitUntil("outgoing coordinator torn down") { await outgoing.teardownCount == 1 })
    #expect(runtime.composition.environment.downloadCoordinator == nil)
  }

  @Test("a rebuild that keeps the cached coordinator does not tear the live queue down")
  func rebuildKeepsASharedCoordinator() async throws {
    PodcastBackgroundRefreshHardware.cachedServices = nil
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let runtime = Factory().runtime()
    runtime.rebuild()
    let first = try #require(runtime.composition.environment.downloadCoordinator)

    runtime.rebuild(keepingPreparedArtwork: true, keepingNavigation: true)

    let second = try #require(runtime.composition.environment.downloadCoordinator)
    #expect(second === first)
    // The teardown would run in an unawaited task, so let any such task settle before proving it
    // never ran; a single yield need not reach it.
    await awaitQuiescence("no teardown of the kept coordinator") { "\(await first.teardownCount)" }
    #expect(await first.teardownCount == 0)
  }

  @Test("starting runs the launch sequence once, however many entry points ask")
  func startIsSingleFlight() async {
    let factory = Factory()
    let runtime = factory.runtime()

    let first = runtime.start()
    let second = runtime.start()
    await first?.value

    #expect(first != nil)
    #expect(first == second)
    #expect(runtime.start() == first)
    #expect(factory.modes == [.automatic])
  }

  @Test("starting before storage is available composes nothing and can be retried")
  func startWaitsForStorage() async {
    let factory = Factory()
    let storage = Storage(isAvailable: false)
    let runtime = factory.runtime(bootstrap: { storage.isAvailable ? factory.ready() : .storageUnavailable })

    #expect(runtime.start() == nil)
    #expect(factory.modes.isEmpty)

    storage.isAvailable = true
    await runtime.start()?.value

    #expect(factory.modes == [.automatic])
  }

  @Test("readiness follows the bootstrap: starting, then ready once a graph exists")
  func readinessBecomesReady() {
    let runtime = Factory().runtime()
    #expect(runtime.readiness == .starting)

    #expect(runtime.prepare() != nil)

    #expect(runtime.readiness == .ready)
  }

  @Test("storage that cannot open yet is reported as unavailable, then ready after a retry")
  func readinessReportsUnavailableStorage() {
    let factory = Factory()
    let storage = Storage(isAvailable: false)
    let runtime = factory.runtime(bootstrap: { storage.isAvailable ? factory.ready() : .storageUnavailable })

    #expect(runtime.prepare() == nil)
    #expect(runtime.readiness == .storageUnavailable)

    storage.isAvailable = true
    #expect(runtime.prepare() != nil)
    #expect(runtime.readiness == .ready)
  }

  @Test("a failed bootstrap is a bounded error state that composes and starts nothing")
  func failedBootstrapComposesNothing() {
    let factory = Factory()
    let runtime = factory.runtime(bootstrap: { .failed(.accountUnreadable) })

    #expect(runtime.prepare() == nil)
    #expect(runtime.start() == nil)

    #expect(runtime.readiness == .failed(.accountUnreadable))
    #expect(factory.modes.isEmpty)
    #expect(runtime.current == nil)
  }

  @Test("a change of readiness invalidates its readers")
  func readinessChangeIsObservable() {
    let runtime = Factory().runtime()
    let changed = Flag()
    withObservationTracking {
      _ = runtime.readiness
    } onChange: {
      changed.set()
    }

    runtime.prepare()

    #expect(changed.isSet)
  }

  @Test("a start refused for storage runs once the storage wake-up fires")
  func startRetriesOnStorageWakeUp() async {
    let factory = Factory()
    let storage = Storage(isAvailable: false)
    let (wakeUps, wake) = AsyncStream.makeStream(of: Void.self)
    let runtime = factory.runtime(
      bootstrap: { storage.isAvailable ? factory.ready() : .storageUnavailable },
      storageWakeUps: { wakeUps })

    #expect(runtime.start() == nil)
    // A wake-up while the store still cannot open keeps waiting.
    wake.yield()
    await awaitQuiescence("runtime still waiting for storage") { "\(runtime.current == nil)|\(runtime.readiness)" }
    #expect(runtime.current == nil)

    storage.isAvailable = true
    wake.yield()
    await waitUntil("runtime opened after the wake-up") { runtime.current != nil }

    #expect(runtime.readiness == .ready)
    #expect(factory.modes == [.automatic])
    await runtime.start()?.value
    #expect(factory.modes == [.automatic])
  }

  @Test("the bootstrap's account state reaches the launch graph")
  func launchGraphUsesBootstrapAccountState() {
    let factory = Factory()
    let runtime = factory.runtime(bootstrap: {
      guard case .ready(let launch) = factory.ready() else { return .storageUnavailable }
      return .ready(
        .init(database: launch.database, accountState: .init(account: nil, removalIsPending: true)))
    })

    #expect(runtime.prepare()?.environment.composition == .removalPending)
  }

  @Test("the car has no commands until a signed-in runtime graph exists")
  func carPlayActionsNeedARuntimeGraph() {
    let runtime = Factory().runtime()
    #expect(runtime.carPlayActions == nil)

    // The launch graph of an empty store is the setup graph.
    runtime.prepare()
    #expect(runtime.carPlayActions == nil)

    runtime.rebuild()
    let actions = runtime.carPlayActions
    #expect(actions != nil)
    #expect(actions?.generation == runtime.generation)
    #expect(runtime.carPlayActions === actions)
  }

  @Test("replacing the graph leaves the outgoing car commands refusing everything")
  func replacedGraphRevokesCarPlayActions() async throws {
    let runtime = Factory().runtime()
    runtime.prepare()
    runtime.rebuild()
    let outgoing = try #require(runtime.carPlayActions)

    runtime.rebuild(keepingPreparedArtwork: true, keepingNavigation: true)

    let current = try #require(runtime.carPlayActions)
    #expect(current !== outgoing)
    #expect(current.generation == runtime.generation)
    #expect(await outgoing.resumeLastPlayed() == .rejected(.staleGeneration))
    #expect(outgoing.setRate(1.5, generation: outgoing.generation) == .rejected(.staleGeneration))
  }

  @Test("the car's lists belong to one generation and are replaced with the graph")
  func carPlayBrowseFollowsTheGraph() throws {
    let runtime = Factory().runtime()
    runtime.prepare()
    #expect(runtime.carPlayBrowse == nil)

    runtime.rebuild()
    let first = try #require(runtime.carPlayBrowse)
    #expect(first.generation == runtime.generation)
    #expect(runtime.carPlayBrowse === first)

    runtime.rebuild(keepingPreparedArtwork: true, keepingNavigation: true)
    let second = try #require(runtime.carPlayBrowse)
    #expect(second !== first)
    #expect(second.generation == runtime.generation)
    // A row from the outgoing lists carries a generation the current commands refuse.
    #expect(first.generation != runtime.carPlayActions?.generation)
  }

  @Test("the car builds its graph in podcasts-only with Smart Lists available")
  func carPlayBuildsInPodcastsOnly() throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let factory = Factory()
    let runtime = factory.runtime(bootstrap: { factory.ready(podcastsOnlyModeEnabled: true) })

    #expect(runtime.prepare()?.environment.composition == .podcastsOnly)
    let composition = try #require(runtime.current)
    let browse = try #require(runtime.carPlayBrowse)
    let actions = try #require(runtime.carPlayActions)

    #expect(browse.generation == runtime.generation)
    #expect(actions.generation == runtime.generation)
    // The Podcasts tab's Smart Lists need both the services and a list's run starter.
    #expect(composition.environment.smartListServices != nil)
    #expect(composition.smartListPlayback != nil)
  }

  @Test("the car's root state follows the graph: signed out in setup, ready in podcasts-only")
  func carPlayRootStateFollowsTheGraph() async throws {
    defer { PodcastBackgroundRefreshHardware.cachedServices = nil }
    let setupRuntime = Factory().runtime()
    setupRuntime.prepare()
    #expect(try Self.carPlayEnvironment(for: setupRuntime).rootState() == .signedOut)

    let factory = Factory()
    let runtime = factory.runtime(bootstrap: { factory.ready(podcastsOnlyModeEnabled: true) })
    runtime.prepare()
    let car = try Self.carPlayEnvironment(for: runtime)

    #expect(car.rootState() == .ready)
    let graph = try #require(car.graph())
    #expect(graph.tabs == [.continueListening, .podcasts, .downloads])
    // Listen offers and Resume are book-only; the mode leaves both unset.
    #expect(graph.listenOffer("book") == nil)
    #expect(await graph.resumeBookID() == nil)
  }

  /// The fixture's removal cannot finish, since its journal names no reachable account. That half
  /// is pinned here. The reset after a completed removal needs the real removal sequence and is not
  /// covered by this suite.
  @Test("a removal still pending after launch keeps its removal-only graph")
  func launchKeepsUnfinishedRemovalGraph() async throws {
    let database = try AppDatabase.inMemory()
    try AccountRemovalJournalStore(database: database).create(
      AccountRemovalJournalRecord(
        serverBaseURL: "https://pending-removal.invalid",
        serverUserId: "pending-removal-user",
        accountRowId: 1,
        downloadsRootRelativePath: "Downloads",
        createdAt: Date()
      ))
    let factory = Factory(database: database)
    let runtime = factory.runtime()
    let launch = runtime.composition
    #expect(launch.environment.composition == .removalPending)

    await runtime.start()?.value

    #expect(factory.modes == [.automatic])
    #expect(runtime.composition === launch)
    #expect(launch.root.navigation.presentation == .removalPending)
    #expect(factory.clears.isEmpty)
  }

  @Test("a logout clears the notification route")
  func logoutClearsProcessWideState() {
    let factory = Factory()
    let runtime = factory.runtime()

    runtime.resetAfterLogout()

    #expect(factory.clears == [.notificationRoutes])
  }

  // MARK: - Account-boundary steps

  @Test("podcasts-only can be entered from a graph with a sync engine, so the entry stops it")
  func podcastsOnlyCanLeaveASyncEngine() async throws {
    // The guard admits any graph presenting welcome-capable setup: no account, no removal, no
    // flag. At launch that is the setup graph, which composes no engine.
    let runtime = Factory().runtime()
    let setup = runtime.composition
    #expect(setup.environment.composition == .setup)
    #expect(setup.root.allowsWelcome)
    #expect(setup.environment.shutDownSync() == nil)

    // A `.runtime` graph composed with no account presents the same setup and passes the same
    // guard, but it does compose an engine. Production rebuilds only after a login, so only a
    // rebuild that finds no account row reaches this; the entry must still not leave that engine
    // answering the process-wide lifecycle.
    runtime.rebuild()
    let accountless = runtime.composition
    #expect(accountless.environment.composition == .runtime)
    #expect(accountless.root.allowsWelcome)
    #expect(accountless.root.navigation.presentation == .setup)
    let engine = try #require(accountless.environment.dependencies.sync as? SyncEngine)
    #expect(Self.isShutDown(engine) == false)

    #expect(runtime.enterPodcastsOnly(from: accountless.root.setupFlow))

    #expect(await waitUntil("outgoing engine shut down") { Self.isShutDown(engine) == true })
  }

  @Test("an account boundary purges prepared artwork; an address switch and podcasts-only keep it")
  func preparedArtworkFollowsTheAccountBoundary() {
    PodcastBackgroundRefreshHardware.cachedServices = nil
    defer {
      PreparedArtworkCache.shared.removeAll()
      PodcastBackgroundRefreshHardware.cachedServices = nil
    }
    let factory = Factory()
    let runtime = factory.runtime(setPodcastsOnlyModeEnabled: { [factory] in
      factory.podcastsOnlyModeEnabled = true
    })
    let key = ArtworkKey(
      accountScope: ArtworkAccountScope("https://app-runtime.test"),
      itemID: "item-\(UUID().uuidString)",
      variant: .libraryThumbnail(pixelWidth: 8),
      revision: ArtworkRevision("1"))
    let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { _ in }
    func seeded() -> Bool { PreparedArtworkCache.shared.image(for: key) != nil }

    PreparedArtworkCache.shared.insert(image, for: key)
    #expect(runtime.enterPodcastsOnly(from: runtime.composition.root.setupFlow))
    #expect(seeded())

    runtime.rebuild(keepingPreparedArtwork: true)
    #expect(seeded())

    runtime.rebuild()
    #expect(!seeded())

    PreparedArtworkCache.shared.insert(image, for: key)
    runtime.resetAfterLogout()
    #expect(!seeded())
  }

  @MainActor
  private final class Factory {
    enum Clear { case notificationRoutes }

    private(set) var modes: [AppEnvironment.Mode] = []
    private(set) var clears: [Clear] = []
    /// What the device's podcasts-only flag would be. The factory passes it through
    /// `AccountLaunchState` so the real composition chooses the mode without any test writing
    /// `UserDefaults.standard`.
    var podcastsOnlyModeEnabled = false
    /// The one store every graph of this factory's runtime is composed against, as on disk. An
    /// in-memory store cannot fail to open, so a trap here means a broken fixture.
    private let opened: AppDatabase
    private let hardware = PlaybackHardware(remoteCommandCenter: FakeRemoteCommandRegistering())

    var database: AppDatabase { opened }

    init(database: AppDatabase? = nil) {
      opened = database ?? (try! AppDatabase.inMemory())
    }

    /// What a successful bootstrap hands the runtime: one store for every graph it composes.
    func ready(podcastsOnlyModeEnabled: Bool = false) -> AppBootstrap.Outcome {
      AppBootstrap.run(
        database: { [self] in opened }, isProtectedDataAvailable: { true },
        podcastsOnlyModeEnabled: podcastsOnlyModeEnabled)
    }

    func runtime(
      bootstrap: (@MainActor () -> AppBootstrap.Outcome)? = nil,
      storageWakeUps: @escaping @MainActor () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
      setPodcastsOnlyModeEnabled: @escaping @MainActor () -> Void = {}
    ) -> AppRuntime {
      AppRuntime(
        bootstrap: bootstrap ?? { [self] in ready() },
        makeComposition: { [self] mode, database, accountState, continuing in
          modes.append(mode)
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "whirr-app-runtime-\(UUID().uuidString)", isDirectory: true)
          // A replacement graph reads the flag from the store in production; here the factory is
          // the store's answer, so tests choose the mode without touching process defaults.
          let state =
            accountState
            ?? AccountLaunchState(
              account: try? AccountDAO(database: database).fetch(), removalIsPending: false,
              podcastsOnlyModeEnabled: podcastsOnlyModeEnabled)
          return RootComposition(
            hardware: hardware,
            mode: mode, database: database, accountState: state,
            applicationSupportDirectory: directory, watchCompanionRuntime: nil, continuing: continuing)
        }, storageWakeUps: storageWakeUps,
        clearNotificationRoutes: { [self] in clears.append(.notificationRoutes) },
        setPodcastsOnlyModeEnabled: setPodcastsOnlyModeEnabled,
        // Inert. The production triggers watch the process's real player and network.
        makeEndpointTriggers: { _ in
          EndpointSwitchTriggers(
            observe: {
              .init(
                graphGeneration: 0, switchGeneration: nil, isServerUnreachable: false,
                isPlaybackIntended: false)
            }, hasGraph: { false }, perform: { _ in }, networkChanges: { _ in })
        })
    }
  }

  private static func carPlayEnvironment(for runtime: AppRuntime) throws -> CarPlayEnvironment {
    let defaults = try #require(UserDefaults(suiteName: "car-play-\(UUID().uuidString)"))
    return CarPlayEnvironment.production(
      runtime: runtime, defaults: defaults,
      limits: {
        CarPlayLimits(
          maximumTabCount: 4, maximumItemCount: 12, imagePixelSize: 90, isDark: false)
      })
  }

  /// `SyncEngine` exposes no shutdown state, so the stored flag is read through reflection, as
  /// `AppEnvironmentCompositionTests` does.
  private static func isShutDown(_ engine: SyncEngine) -> Bool? {
    Mirror(reflecting: engine).children.first { $0.label == "isShutdown" }?.value as? Bool
  }

  private static let noNetworkPath = ServerReachability.unreachable(
    .noNetworkPath, since: Date(timeIntervalSince1970: 0))

  private static func dismissOfflinePrompt(in runtime: AppRuntime) {
    let prompt = runtime.composition.root.offlinePrompt
    prompt.observe(noNetworkPath)
    prompt.dismiss()
  }

  @MainActor
  private final class Storage {
    var isAvailable: Bool
    init(isAvailable: Bool) { self.isAvailable = isAvailable }
  }

  /// `withObservationTracking`'s `onChange` is `@Sendable`. Every use here is on the main actor.
  private final class Flag: @unchecked Sendable {
    private(set) nonisolated(unsafe) var isSet = false
    nonisolated func set() { isSet = true }
  }
}
