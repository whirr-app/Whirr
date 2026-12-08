import AppModel
import Persistence
import Testing

@testable import Whirr

/// Where the expanded player's byline leads: a podcast episode's show, or a book's author in the
/// Library section.
@Suite struct PlayerBylineNavigationPresentationTests {

  @Test func podcastBylineOpensItsShowWhileAudiobookBylineRequestsAnAuthor() {
    #expect(
      PlayerBylineNavigationPresentation.destination(
        itemID: "show-1", episodeID: "episode-1", byline: "The Show")
        == .podcastShow(itemID: "show-1"))
    #expect(
      PlayerBylineNavigationPresentation.destination(
        itemID: "book-1", episodeID: nil, byline: "Ursula K. Le Guin")
        == .author(named: "Ursula K. Le Guin"))
    #expect(
      PlayerBylineNavigationPresentation.destination(
        itemID: "book-1", episodeID: nil, byline: "  ") == nil)
  }

  @Test func audiobookBylineResolvesTheFirstDisplayedAuthorToItsLibraryEntity() {
    let pratchett = AuthorSeriesEntity(
      kind: .author, entityID: "author-pratchett", name: "Terry Pratchett", libraryID: "library-1")
    let gaiman = AuthorSeriesEntity(
      kind: .author, entityID: "author-gaiman", name: "Neil Gaiman", libraryID: "library-1")

    #expect(
      PlayerBylineNavigationPresentation.authorEntity(
        named: "Neil Gaiman, Terry Pratchett", among: [pratchett, gaiman]) == gaiman)
  }

  @Test func tappableBylineExplainsItsDestinationToVoiceOver() {
    #expect(
      PlayerBylineNavigationPresentation.accessibilityHint(for: .podcastShow(itemID: "show-1"))
        == "Opens this show in Library")
    #expect(
      PlayerBylineNavigationPresentation.accessibilityHint(for: .author(named: "N. K. Jemisin"))
        == "Opens this author in Library")
  }

  @Test func bylineDestinationsOpenInsideTheLibrarySection() {
    let author = AuthorSeriesEntity(
      kind: .author, entityID: "author-1", name: "N. K. Jemisin", libraryID: "library-1")

    #expect(
      PlayerBylineNavigationPresentation.libraryDestination(
        for: .podcastShow(itemID: "show-1"))
        == NavigationModel.Destination(
          section: .library, path: [.podcastShow(itemID: "show-1")]))
    #expect(
      PlayerBylineNavigationPresentation.libraryDestination(
        for: .author(named: author.name), authorEntity: author)
        == NavigationModel.Destination(
          section: .library,
          path: [.author(id: "author-1", libraryID: "library-1")]))
  }
}
