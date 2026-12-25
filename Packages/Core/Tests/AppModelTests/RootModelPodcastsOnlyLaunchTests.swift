import Foundation
import Persistence
import SyncEngine
import TestSupport
import Testing

@testable import AppModel
@testable import SyncEngine

extension RootModelTests {
  // MARK: - Podcasts-only launch matrix

  @Test func noAccountAndNoFlagLandsInSetup() {
    let model = RootModel(dependencies: makeDependencies())

    #expect(model.allowsWelcome)
    #expect(model.navigation.presentation == .setup)
    #expect(model.navigation.section == .home)
  }

  @Test func noAccountWithTheFlagLandsInPodcastsOnlyOnThePodcastsSection() {
    let model = RootModel(
      dependencies: makeDependencies(
        nativePodcastSubscriptionsReading: RootNativeSubscriptionsAccess(enabled: true),
        isPodcastsOnlyModeEnabled: true))

    #expect(!model.allowsWelcome)
    #expect(model.navigation.presentation == .podcastsOnly)
    #expect(model.navigation.section == .podcasts)
    #expect(model.navigation.tabSet == .podcastsOnly)
    #expect(model.navigation.drawnSections == [.podcasts, .shows, .upNext, .search])
  }

  /// The mode has no server, so no server podcast library can be included. Without this the
  /// Home placeholder waits on a server shows projection that never loads.
  @Test func podcastsOnlyHasNoIncludedServerPodcastLibrary() {
    let model = RootModel(
      dependencies: makeDependencies(
        nativePodcastSubscriptionsReading: RootNativeSubscriptionsAccess(enabled: true),
        isPodcastsOnlyModeEnabled: true))

    #expect(model.navigation.presentation == .podcastsOnly)
    #expect(model.hasIncludedPodcastLibrary == false)
    #expect(model.showsPodcastsTab)
  }

  /// Every logout this graph offers asks in the setup flow's words, so the flag decides the
  /// promise once, here, instead of travelling through the views that show it.
  @Test func theLogoutMessagePromisesTheReturnOnlyWithTheFlag() {
    let connected = RootModel(dependencies: makeDependencies())
    let flagged = RootModel(dependencies: makeDependencies(isPodcastsOnlyModeEnabled: true))

    #expect(
      connected.setupFlow.logoutMessage == SettingsCopy.logoutMessage(returnsToPodcasts: false))
    #expect(flagged.setupFlow.logoutMessage == SettingsCopy.logoutMessage(returnsToPodcasts: true))
  }

  /// The connected app is unchanged: an authenticated, fully selected account lands in the shell
  /// whether or not the device carries the flag.
  @Test func anAuthenticatedCompleteAccountOutranksTheFlag() {
    let account = FakeAccountLifecycle()
    account.isAuthenticated = true

    let model = RootModel(
      dependencies: makeDependencies(
        account: account,
        hasConfiguredIncludedLibrary: { true },
        isPodcastsOnlyModeEnabled: true))

    #expect(model.navigation.presentation == .shell)
    #expect(model.navigation.tabSet == .connected)
    #expect(model.browseModel != nil)
    #expect(model.searchModel != nil)
  }

  /// Mid-login selection owns the screen: the flag never turns it into the podcasts-only mode.
  @Test func anAuthenticatedPendingSelectionStaysInSetupEvenWithTheFlag() {
    let account = FakeAccountLifecycle()
    account.isAuthenticated = true

    let model = RootModel(
      dependencies: makeDependencies(
        account: account,
        isLibrarySelectionPending: { true },
        hasConfiguredIncludedLibrary: { true },
        isPodcastsOnlyModeEnabled: true))

    #expect(!model.allowsWelcome)
    #expect(model.navigation.presentation == .setup)
    #expect(model.navigation.section == .home)
    #expect(model.browseModel == nil)
    #expect(model.searchModel == nil)
  }

  @Test func pendingSelectionSuppressesWelcomeBeforeResume() {
    let account = FakeAccountLifecycle()
    account.isAuthenticated = true
    let model = RootModel(
      dependencies: makeDependencies(account: account, isLibrarySelectionPending: { true }))
    #expect(model.setupFlow.state == .idle)
    #expect(!model.allowsWelcome)
  }

  @Test func restoredRowWithoutCredentialsCanStillChoosePodcasts() {
    let account = FakeAccountLifecycle()
    account.storedServerDisplayString = "abs.example.com"
    let model = RootModel(dependencies: makeDependencies(account: account))
    #expect(model.allowsWelcome)
  }

  @Test func aSurvivingRemovalOutranksTheFlag() {
    let model = RootModel(
      dependencies: makeDependencies(
        isRemovalPendingSynchronously: { true },
        isPodcastsOnlyModeEnabled: true))

    #expect(!model.allowsWelcome)
    #expect(model.navigation.presentation == .removalPending)
    #expect(model.browseModel == nil)
    #expect(model.searchModel == nil)
  }

  // MARK: - Library resolution

  /// No account means the unauthenticated guard returns before any browse/search model is built,
  /// and the podcasts-only presentation does not change that.
  @Test func coldLaunchResolutionBuildsNoLibraryModelsInPodcastsOnly() {
    let model = RootModel(
      dependencies: makeDependencies(
        nativePodcastSubscriptionsReading: RootNativeSubscriptionsAccess(enabled: true),
        isPodcastsOnlyModeEnabled: true))

    model.resolveLibraryAtColdLaunch()
    model.resolveLibraryIfAuthenticated()

    #expect(model.navigation.presentation == .podcastsOnly)
    #expect(model.browseModel == nil)
    #expect(model.searchModel == nil)
    #expect(model.isNoAccessibleLibrary == false)
  }

  /// Signing in from the mode's Settings writes selection rows before the success hold ends and
  /// the graph is rebuilt. The snapshot that write produces must not move this graph, whose tab
  /// set is fixed, into the connected shell or setup.
  @Test func aSelectionSnapshotAfterSignInLeavesThePodcastsOnlyGraphInPlace() async {
    let account = FakeAccountLifecycle()
    let selection = RootSelectionAccess(
      snapshot: Self.mixedSelectionSnapshot(podcastIncluded: false))
    let model = RootModel(
      dependencies: makeDependencies(
        account: account,
        librarySelectionReading: selection,
        hasConfiguredIncludedLibrary: { true },
        isPodcastsOnlyModeEnabled: true))
    #expect(model.navigation.presentation == .podcastsOnly)

    account.isAuthenticated = true
    selection.emit(Self.mixedSelectionSnapshot(podcastIncluded: true))

    #expect(await waitUntil { model.hasIncludedPodcastLibrary })
    #expect(model.navigation.presentation == .podcastsOnly)
    #expect(model.browseModel == nil)
  }

  // MARK: - Podcast tab removal

  /// The mode draws Home, Shows and Downloads, so there is nowhere to move the selection to and
  /// nothing that should be cleared. The composition holds native subscriptions on, which is why
  /// the removal path should not fire there in the first place.
  @Test func podcastTabRemovalIsInertInPodcastsOnly() async {
    let selection = RootSelectionAccess(
      snapshot: Self.mixedSelectionSnapshot(podcastIncluded: true))
    let model = RootModel(
      dependencies: makeDependencies(
        librarySelectionReading: selection,
        isPodcastsOnlyModeEnabled: true))

    #expect(await waitUntil { model.hasIncludedPodcastLibrary })
    // An ABS route, so the native-subscription truncation above cannot account for its loss.
    model.navigation.navigate(to: .podcastShows)

    selection.emit(Self.mixedSelectionSnapshot(podcastIncluded: false))

    #expect(await waitUntil { model.hasIncludedPodcastLibrary == false })
    #expect(model.showsPodcastsTab == false)
    #expect(model.navigation.section == .podcasts)
    #expect(model.navigation[pathFor: .podcasts] == [.podcastShows])
  }
}
