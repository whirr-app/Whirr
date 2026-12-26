import Foundation
import Observation
import Persistence
import Testing

@testable import AppModel

/// The podcasts-only launch draws Home, Library and Search. Every way a section can change must
/// land on a drawn one, while the connected app keeps every section it already had exactly where
/// it was and redirects the mode's own tabs to the screens it already uses.
@MainActor
@Suite struct NavigationModelPodcastsOnlyTests {

  @Test func genreBackReturnsToSearchAfterOpeningAShow() {
    let model = NavigationModel(presentation: .podcastsOnly)
    model.showSearchRoot()
    model.navigate(to: .podcastGenre("Health & Fitness"))
    let genre = model.current
    #expect(NavigationModel.Destination(deepLinkPath: genre.deepLinkPath) == genre)
    #expect(NavigationModel.Destination(deepLinkPath: "search/podcast-genre/Unknown") == nil)
    model.navigate(to: .podcastShow(itemID: "rss:1"))
    model.pop()
    #expect(model.current == genre)
    model.pop()
    #expect(model.section == .search)
    #expect(model[pathFor: .search].isEmpty)
  }

  // MARK: - Tab set

  @Test func podcastsOnlyDrawsHomeLibraryAndSearch() {
    let model = NavigationModel(presentation: .podcastsOnly)

    #expect(model.tabSet == .podcastsOnly)
    #expect(model.drawnSections == [.podcasts, .shows, .upNext, .search])
    #expect(model.section == .podcasts)
  }

  @Test func everyPresentationThatIsNotPodcastsOnlyDrawsTheConnectedSet() {
    for presentation in [
      NavigationModel.Presentation.setup, .shell, .removalPending,
    ] {
      let model = NavigationModel(presentation: presentation)
      #expect(model.tabSet == .connected, "\(presentation)")
      #expect(
        model.drawnSections == [.home, .library, .podcasts, .search, .settings],
        "\(presentation)")
    }
  }

  @Test func isShellCoversTheConnectedShellAndThePodcastsOnlyOne() {
    #expect(NavigationModel.Presentation.shell.isShell)
    #expect(NavigationModel.Presentation.podcastsOnly.isShell)
    #expect(NavigationModel.Presentation.setup.isShell == false)
    #expect(NavigationModel.Presentation.removalPending.isShell == false)
  }

  // MARK: - Redirects into the drawn set

  @Test(
    arguments: [
      NavigationModel.Section.home, NavigationModel.Section.library,
      NavigationModel.Section.settings,
    ])
  func constructingWithAnUndrawnSectionResolvesIt(section: NavigationModel.Section) {
    let model = NavigationModel(presentation: .podcastsOnly, section: section)

    #expect(model.section == .podcasts)
  }

  @Test(
    arguments: [
      NavigationModel.Section.home, NavigationModel.Section.library,
      NavigationModel.Section.settings,
    ])
  func directWritesOfAnUndrawnSectionResolveIt(section: NavigationModel.Section) {
    let model = NavigationModel(presentation: .podcastsOnly)
    model.section = .podcasts

    model.section = section

    #expect(model.section == .podcasts)
  }

  @Test(arguments: [
    NavigationModel.Route.itemDetail(itemID: "book-1"), NavigationModel.Route.author(id: "author-1"),
  ])
  func navigatingToAnUndrawnDestinationLandsItsPathInPodcasts(route: NavigationModel.Route) {
    let model = NavigationModel(presentation: .podcastsOnly)

    model.navigate(to: NavigationModel.Destination(section: .library, path: [route]))

    #expect(model.section == .podcasts)
    #expect(model[pathFor: .podcasts] == [route])
    #expect(model[pathFor: .library].isEmpty)
  }

  @Test func showSearchRootSelectsTheDrawnSearchTab() {
    let model = NavigationModel(presentation: .podcastsOnly)

    model.showSearchRoot()

    #expect(model.section == .search)
    #expect(model[pathFor: .search].isEmpty)
  }

  /// Downloads is a row on the Library tab now, so a widget or intent that names the section lands
  /// on Library with the Downloads screen pushed, replacing whatever Library had open.
  @Test func downloadsRedirectsToLibraryWithTheDownloadsScreenPushed() {
    let downloads = NavigationModel.Route.homeMore(section: .downloaded, filter: .all)
    let constructed = NavigationModel(presentation: .podcastsOnly, section: .downloads)
    let written = NavigationModel(presentation: .podcastsOnly)
    written.section = .downloads
    let navigated = NavigationModel(presentation: .podcastsOnly)
    navigated[pathFor: .shows] = [.podcastShow(itemID: "rss:7")]

    navigated.navigate(to: NavigationModel.Destination(section: .downloads))

    #expect(constructed.section == .shows)
    #expect(constructed[pathFor: .shows] == [downloads])
    #expect(written.section == .shows)
    #expect(written[pathFor: .shows] == [downloads])
    #expect(navigated.section == .shows)
    #expect(navigated[pathFor: .shows] == [downloads])
  }

  @Test func pushedRoutesLandOnThePodcastsStack() {
    let model = NavigationModel(presentation: .podcastsOnly, section: .home)

    model.navigate(to: .podcastShows)

    #expect(model.section == .podcasts)
    #expect(model[pathFor: .podcasts] == [.podcastShows])
  }

  /// Settings is a sheet raised over whatever section is showing, not a tab: a settings deep link
  /// must keep working in the mode without moving the selection.
  @Test func aSettingsDestinationStillRaisesSettingsOverPodcasts() {
    let model = NavigationModel(presentation: .podcastsOnly)

    model.navigate(to: NavigationModel.Destination(section: .settings, path: [.storage]))

    #expect(model.section == .podcasts)
    #expect(model.settingsPresentation == .presented)
    #expect(model[pathFor: .settings] == [.storage])
  }

  @Test func adoptLocationResolvesTheIncomingSection() {
    let outgoing = NavigationModel(presentation: .shell, section: .library)
    outgoing[pathFor: .library] = [.itemDetail(itemID: "book-1")]
    let incoming = NavigationModel(presentation: .podcastsOnly)

    incoming.adoptLocation(from: outgoing)

    #expect(incoming.section == .podcasts)
    #expect(incoming[pathFor: .library] == [.itemDetail(itemID: "book-1")])
    #expect(incoming.presentation == .podcastsOnly)
  }

  @Test func resetForLogoutLandsOnADrawnSection() {
    let model = NavigationModel(presentation: .podcastsOnly)
    model.navigate(to: .podcastShows)

    model.resetForLogout()

    #expect(model.presentation == .setup)
    #expect(model.section == .podcasts)
    #expect(model.drawnSections == [.podcasts, .shows, .upNext, .search])
  }

  // MARK: - The mode's own sections

  @Test(arguments: [
    NavigationModel.Section.shows, NavigationModel.Section.upNext, NavigationModel.Section.search,
  ])
  func theModeDrawsLibraryAndSearchAsWritten(section: NavigationModel.Section) {
    let constructed = NavigationModel(presentation: .podcastsOnly, section: section)
    let written = NavigationModel(presentation: .podcastsOnly)
    written.section = section

    #expect(constructed.section == section)
    #expect(written.section == section)
  }

  @Test(arguments: [
    NavigationModel.Section.shows, NavigationModel.Section.upNext, NavigationModel.Section.search,
  ])
  func navigatingToAModeTabKeepsItsPath(section: NavigationModel.Section) {
    let model = NavigationModel(presentation: .podcastsOnly)

    model.navigate(
      to: NavigationModel.Destination(section: section, path: [.podcastShow(itemID: "rss:7")]))

    #expect(model.section == section)
    #expect(model[pathFor: section] == [.podcastShow(itemID: "rss:7")])
  }

  // MARK: - Connected redirects of the mode's tabs

  @Test func theConnectedSetSendsUpNextHomeNotToPodcasts() {
    let constructed = NavigationModel(presentation: .shell, section: .upNext)
    let written = NavigationModel(presentation: .shell)
    written.section = .upNext

    #expect(constructed.section == .home)
    #expect(constructed[pathFor: .home].isEmpty)
    #expect(written.section == .home)
    #expect(written[pathFor: .home].isEmpty)
  }

  @Test func theConnectedSetSendsShowsToTheFollowedShowsPage() {
    let constructed = NavigationModel(presentation: .shell, section: .shows)
    let written = NavigationModel(presentation: .shell)
    written.section = .shows

    #expect(constructed.section == .podcasts)
    #expect(constructed[pathFor: .podcasts] == [.nativePodcastShows])
    #expect(written.section == .podcasts)
    #expect(written[pathFor: .podcasts] == [.nativePodcastShows])
  }

  @Test func theConnectedSetSendsDownloadsToHomesDownloadsShelf() {
    let downloads = NavigationModel.Route.homeMore(section: .downloaded, filter: .all)
    let constructed = NavigationModel(presentation: .shell, section: .downloads)
    let written = NavigationModel(presentation: .shell)
    written.section = .downloads

    #expect(constructed.section == .home)
    #expect(constructed[pathFor: .home] == [downloads])
    #expect(written.section == .home)
    #expect(written[pathFor: .home] == [downloads])
  }

  @Test func navigatingToTheModeTabsInTheConnectedSetInstallsTheirScreens() {
    let model = NavigationModel(presentation: .shell)

    model.navigate(to: NavigationModel.Destination(section: .shows))
    #expect(model.section == .podcasts)
    #expect(model[pathFor: .podcasts] == [.nativePodcastShows])

    model.navigate(to: NavigationModel.Destination(section: .downloads))
    #expect(model.section == .home)
    #expect(model[pathFor: .home] == [.homeMore(section: .downloaded, filter: .all)])
  }

  @Test func restoringAModeTokenInTheConnectedSetRedirectsIt() throws {
    let shows = try #require(NavigationModel.Destination(deepLinkPath: "shows"))
    let downloads = try #require(NavigationModel.Destination(deepLinkPath: "downloads"))
    let model = NavigationModel(presentation: .shell)

    model.navigate(to: shows)
    #expect(model.section == .podcasts)
    #expect(model[pathFor: .podcasts] == [.nativePodcastShows])

    model.navigate(to: downloads)
    #expect(model.section == .home)
    #expect(model[pathFor: .home] == [.homeMore(section: .downloaded, filter: .all)])
  }

  @Test func restoringAModeTokenInTheModeLandsOnADrawnSection() throws {
    let shows = try #require(NavigationModel.Destination(deepLinkPath: "shows"))
    let downloads = try #require(NavigationModel.Destination(deepLinkPath: "downloads"))
    let model = NavigationModel(presentation: .podcastsOnly)

    model.navigate(to: shows)
    #expect(model.section == .shows)
    #expect(model[pathFor: .shows].isEmpty)

    model.navigate(to: downloads)
    #expect(model.section == .shows)
    #expect(model[pathFor: .shows] == [.homeMore(section: .downloaded, filter: .all)])
  }

  // MARK: - Connected redirects are the identity

  @Test(arguments: [
    NavigationModel.Section.home, NavigationModel.Section.library,
    NavigationModel.Section.podcasts, NavigationModel.Section.search,
    NavigationModel.Section.settings,
  ])
  func theConnectedSetKeepsEverySectionAsWritten(section: NavigationModel.Section) {
    let constructed = NavigationModel(presentation: .shell, section: section)
    let written = NavigationModel(presentation: .shell)
    written.section = section

    #expect(constructed.section == section)
    #expect(written.section == section)
  }

  @Test func theConnectedSetKeepsEveryDestinationPathInItsOwnSection() {
    let model = NavigationModel(presentation: .shell)

    model.navigate(
      to: NavigationModel.Destination(
        section: .library, path: [.itemDetail(itemID: "book-1")]))

    #expect(model.section == .library)
    #expect(model[pathFor: .library] == [.itemDetail(itemID: "book-1")])
    #expect(model[pathFor: .podcasts].isEmpty)
  }

  // MARK: - Observation

  /// `section` is a computed accessor over a tracked stored property; the Observation macro must
  /// still record a dependency on it, or the shell would stop redrawing when the tab changes.
  @Test func observersOfSectionStillFireThroughTheRedirect() {
    final class Observation: @unchecked Sendable {
      var fired = false
    }
    let observed = Observation()
    let model = NavigationModel(presentation: .podcastsOnly)

    withObservationTracking {
      _ = model.section
    } onChange: {
      MainActor.assumeIsolated { observed.fired = true }
    }

    model.section = .library

    #expect(observed.fired)
    #expect(model.section == .podcasts)
  }

  // MARK: - Notification routes

  @Test(arguments: [
    RSSNotificationResolvedDestination.episode(feedID: 4, identityKey: "e"),
    .show(feedID: 4),
    .latest,
    .podcastsRoot,
  ])
  func rssNotificationDestinationsLandOnPodcastsInTheMode(
    destination: RSSNotificationResolvedDestination
  ) {
    let model = NavigationModel(presentation: .podcastsOnly)

    model.navigate(to: destination)

    #expect(model.section == .podcasts)
    switch destination {
    case .podcastsRoot:
      #expect(model[pathFor: .podcasts].isEmpty)
    case .episode, .show, .latest:
      #expect(model[pathFor: .podcasts].isEmpty == false)
    }
  }
}
