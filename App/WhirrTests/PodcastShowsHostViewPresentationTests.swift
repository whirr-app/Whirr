import AppModel
import Persistence
import Testing

@testable import Whirr

@Suite("Podcast shows host presentation")
struct PodcastShowsHostViewPresentationTests {
  /// Followed List rows state full counts; every other view of either source draws a recent
  /// count, on a cover or a server row. Reading both would count every feed twice.
  @Test("each source reads only the counts its layout draws")
  func countsFollowSourceAndLayout() {
    typealias Presentation = PodcastShowsHostViewPresentation
    for density in [PodcastShowGridDensity.standard, .compact] {
      for source in Presentation.Source.allCases {
        #expect(Presentation.readsLibraryActivity(density: density, source: source) == false)
        #expect(Presentation.readsEpisodeBadges(density: density, scope: .connected, source: source))
      }
    }
    #expect(Presentation.readsLibraryActivity(density: .list, source: .followed))
    #expect(Presentation.readsLibraryActivity(density: .list, source: .server) == false)
    #expect(Presentation.readsEpisodeBadges(density: .list, scope: .connected, source: .followed) == false)
    #expect(Presentation.readsEpisodeBadges(density: .list, scope: .connected, source: .server))
  }

  @Test("route identity selects the corresponding source")
  func routeSelectsSource() {
    #expect(
      PodcastShowsHostViewPresentation.initialSource(for: .podcastShows)
        == .server)
    #expect(
      PodcastShowsHostViewPresentation.initialSource(for: .nativePodcastShows)
        == .followed)
  }

  @Test("a disabled native source falls back to server for a retained server route")
  func disabledNativeSourceFallsBackToServer() {
    #expect(
      PodcastShowsHostViewPresentation.source(
        for: .podcastShows, nativeSubscriptionsEnabled: false)
        == .server)
    #expect(
      PodcastShowsHostViewPresentation.source(
        for: .nativePodcastShows, nativeSubscriptionsEnabled: false)
        == .server)
  }

  @Test("picker labels and source route tokens stay distinct")
  func pickerCopyAndRouteTokens() {
    #expect(
      PodcastShowsHostViewPresentation.Source.allCases.map(\.label)
        == ["Followed", "On your server"])
  }

  @MainActor
  @Test("both historical destinations keep their restoration token and host composition")
  func routeTokensRoundTripThroughTheCombinedHost() {
    let server = NavigationModel.Destination(
      section: .podcasts, path: [.podcastShows])
    let followed = NavigationModel.Destination(
      section: .podcasts, path: [.nativePodcastShows])

    #expect(server.deepLinkPath == "podcasts/podcast-shows")
    #expect(followed.deepLinkPath == "podcasts/your-shows")
    #expect(NavigationModel.Destination(deepLinkPath: server.deepLinkPath) == server)
    #expect(NavigationModel.Destination(deepLinkPath: followed.deepLinkPath) == followed)
  }

  @Test("the source picker exposes availability without changing route identity")
  func sourceAvailabilityIsIndependentFromRouteIdentity() {
    #expect(
      PodcastShowsHostViewPresentation.sourceIsAvailable(
        .server, nativeSubscriptionsEnabled: false))
    #expect(
      PodcastShowsHostViewPresentation.sourceIsAvailable(
        .followed, nativeSubscriptionsEnabled: false) == false)
    #expect(PodcastShowsHostViewPresentation.isNativeOriginating(.nativePodcastShows))
    #expect(PodcastShowsHostViewPresentation.isNativeOriginating(.podcastShows) == false)
  }

  @Test("the root heading chooses a historical route token from live source availability")
  func headingRoutePreservesBothTokens() {
    #expect(
      PodcastShowsHostViewPresentation.headingRoute(
        nativeSubscriptionsEnabled: true, hasFollowedShows: true) == .nativePodcastShows)
    #expect(
      PodcastShowsHostViewPresentation.headingRoute(
        nativeSubscriptionsEnabled: true, hasFollowedShows: false) == .podcastShows)
    #expect(
      PodcastShowsHostViewPresentation.headingRoute(
        nativeSubscriptionsEnabled: false, hasFollowedShows: true) == .podcastShows)
    #expect(
      PodcastShowsHostViewPresentation.headingRoute(
        nativeSubscriptionsEnabled: false, hasFollowedShows: false) == .podcastShows)
  }

  @Test("source switching is blocked while a child has a confirmation")
  @MainActor
  func sourceSwitchGateBlocksConfirmation() {
    let gate = PodcastShowsSourceSwitchGate()
    var confirmationPresented = true
    gate.register(source: .followed) { !confirmationPresented }

    #expect(gate.prepare(source: .followed) == false)
    confirmationPresented = false
    #expect(gate.prepare(source: .followed))
  }
}
