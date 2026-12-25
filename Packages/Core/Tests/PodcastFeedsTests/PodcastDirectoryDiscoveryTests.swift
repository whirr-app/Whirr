import ABSApi
import Foundation
import TestSupport
import Testing

@testable import PodcastFeeds

@Suite("Podcast directory discovery")
struct PodcastDirectoryDiscoveryTests {
  // MARK: - Genre browse

  @Test("builds a genre-scoped show search whose route names the fixed genre")
  func genreRequestShape() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.showResponse()))
    let client = PodcastDirectorySearchClient(httpClient: transport, storefront: "GB")

    _ = try await client.searchShows(genre: "Comedy")

    let request = try #require(transport.requests.first)
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(request.url.path == "/search")
    #expect(items.contains(URLQueryItem(name: "media", value: "podcast")))
    #expect(items.contains(URLQueryItem(name: "entity", value: "podcast")))
    #expect(items.contains(URLQueryItem(name: "attribute", value: "genreIndex")))
    #expect(items.contains(URLQueryItem(name: "limit", value: "25")))
    #expect(items.contains(URLQueryItem(name: "country", value: "gb")))
    #expect(items.contains(URLQueryItem(name: "term", value: "Comedy")))
    #expect(
      request.routeTemplate
        == "/search?media=podcast&entity=podcast&attribute=genreIndex&limit={limit}&country={cc}&term={genre}"
    )
    #expect(request.maximumResponseBytes == PodcastDirectorySearchClient.maximumResponseBytes)
  }

  @Test("offers exactly Apple's English top-level genre names")
  func genreList() {
    #expect(
      PodcastDirectoryGenre.names == [
        "Arts", "Business", "Comedy", "Education", "Fiction", "Government", "Health & Fitness",
        "History", "Kids & Family", "Leisure", "Music", "News", "Religion & Spirituality", "Science",
        "Society & Culture", "Sports", "Technology", "True Crime", "TV & Film",
      ])
  }

  @Test("refuses a genre outside the fixed list without building a request")
  func unknownGenre() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.showResponse()))
    let client = PodcastDirectorySearchClient(httpClient: transport)

    for genre in ["", "Arts & Crafts", "comedy", "News; term=private"] {
      await #expect(throws: PodcastDirectorySearchError.unknownGenre) {
        try await client.searchShows(genre: genre)
      }
    }
    #expect(transport.requests.isEmpty)
  }

  @Test("caches a genre's results for the client's lifetime")
  func genreCache() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.showResponse()))
    let client = PodcastDirectorySearchClient(httpClient: transport)

    let first = try await client.searchShows(genre: "News")
    let second = try await client.searchShows(genre: "News")
    #expect(first == second)
    #expect(transport.requests.count == 1)

    _ = try await client.searchShows(genre: "Comedy")
    #expect(transport.requests.count == 2)
  }

  @Test("coalesces simultaneous taps of one genre")
  func genreCoalescing() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.showResponse()))
    transport.gate.hold()
    let client = PodcastDirectorySearchClient(httpClient: transport)
    let first = Task { try await client.searchShows(genre: "History") }
    let second = Task { try await client.searchShows(genre: "History") }

    #expect(
      await waitUntil("both genre callers to hold the one request") {
        await client.flightWaiterCountForTesting == 2 && transport.requests.count == 1
      })
    transport.gate.release(nil)
    _ = try await first.value
    _ = try await second.value
    #expect(transport.requests.count == 1)
  }

  // MARK: - Episode search

  @Test("builds an episode search and redacts its term from the route")
  func episodeRequestShape() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.episodeResponse()))
    let client = PodcastDirectorySearchClient(httpClient: transport, storefront: "gb")

    _ = try await client.searchEpisodes(term: "private listening interest")

    let request = try #require(transport.requests.first)
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(request.url.path == "/search")
    #expect(items.contains(URLQueryItem(name: "media", value: "podcast")))
    #expect(items.contains(URLQueryItem(name: "entity", value: "podcastEpisode")))
    #expect(items.contains(URLQueryItem(name: "limit", value: "25")))
    #expect(items.contains(URLQueryItem(name: "country", value: "gb")))
    #expect(items.contains(URLQueryItem(name: "term", value: "private listening interest")))
    #expect(items.contains { $0.name == "attribute" } == false)
    #expect(
      request.routeTemplate
        == "/search?media=podcast&entity=podcastEpisode&limit={limit}&country={cc}&term={redacted}")
    #expect(request.routeTemplate.contains("private listening interest") == false)
    #expect(request.maximumResponseBytes == PodcastDirectorySearchClient.maximumResponseBytes)
    #expect(request.headers["Authorization"] == nil)
  }

  @Test("maps episode results, deduplicating by feed plus GUID and then feed plus title")
  func episodeMapping() async throws {
    let body = Data(
      """
      {"results":[
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"Ep A","episodeGuid":"guid-a","releaseDate":"2025-09-03T10:00:00Z","trackTimeMillis":3723000,"artworkUrl100":"https://images.example/one.jpg","episodeUrl":"https://media.example/a.mp3","previewUrl":"https://media.example/a.mp3"},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"Ep A again","episodeGuid":"guid-a"},
        {"feedUrl":"https://feeds.example/two.xml","collectionName":"Show Two","trackName":"Ep A","episodeGuid":"guid-a"},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"Ep B"},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"Ep B"},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"  Ep C  "},
        {"feedUrl":"file:///tmp/feed.xml","collectionName":"Show One","trackName":"Local"},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"   "},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"  ","trackName":"No show"},
        {"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"Ep D","releaseDate":"not a date","trackTimeMillis":0}
      ]}
      """.utf8)
    let client = PodcastDirectorySearchClient(
      httpClient: FakeRedirectCustomizingHTTPClienting(
        fallback: .success(HTTPResponse(statusCode: 200, headers: [:], body: body))))

    let results = try await client.searchEpisodes(term: "episodes")

    // A network cross-posts one episode, GUID and all, to two shows: both stay reachable.
    #expect(results.map(\.title) == ["Ep A", "Ep A", "Ep B", "Ep C", "Ep D"])
    #expect(results.map(\.showTitle) == ["Show One", "Show Two", "Show One", "Show One", "Show One"])
    #expect(results[0].episodeGuid == "guid-a")
    #expect(results[2].episodeGuid == nil)
    #expect(results[0].publishedAt == Date(timeIntervalSince1970: 1_756_893_600))
    #expect(results[0].duration == 3723)
    #expect(results[0].artworkURL == URL(string: "https://images.example/one.jpg"))
    #expect(results[4].publishedAt == nil)
    #expect(results[4].duration == nil)
    #expect(Set(results.map(\.id)).count == results.count)
  }

  @Test("an episode result has no enclosure field for a response to reach")
  func episodeResultHasNoEnclosure() throws {
    let result = PodcastDirectoryEpisodeResult(
      feedURL: try #require(URL(string: "https://feeds.example/one.xml")),
      showTitle: "Show One", title: "Ep A", publishedAt: nil, duration: nil, artworkURL: nil,
      episodeGuid: nil)

    let fields = Set(Mirror(reflecting: result).children.compactMap(\.label))
    #expect(fields.contains("episodeUrl") == false)
    #expect(fields.contains("previewUrl") == false)
    #expect(fields.contains("enclosureURL") == false)
    #expect(fields.contains("feedURL"))
    #expect(fields.contains("episodeGuid"))
  }

  @Test("coalesces simultaneous identical episode searches")
  func episodeCoalescing() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.episodeResponse()))
    transport.gate.hold()
    let client = PodcastDirectorySearchClient(httpClient: transport)
    let first = Task { try await client.searchEpisodes(term: "swift") }
    let second = Task { try await client.searchEpisodes(term: "swift") }

    #expect(
      await waitUntil("both episode callers to hold the one request") {
        await client.flightWaiterCountForTesting == 2 && transport.requests.count == 1
      })
    transport.gate.release(nil)
    _ = try await first.value
    _ = try await second.value
    #expect(transport.requests.count == 1)
  }

  private static func showResponse() -> HTTPResponse {
    let body = #"""
      {"resultCount":1,"results":[{"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","primaryGenreName":"Humour"}]}
      """#
    return HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
  }

  private static func episodeResponse() -> HTTPResponse {
    let body = #"""
      {"resultCount":1,"results":[{"feedUrl":"https://feeds.example/one.xml","collectionName":"Show One","trackName":"Ep A","episodeGuid":"guid-a"}]}
      """#
    return HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
  }
}
