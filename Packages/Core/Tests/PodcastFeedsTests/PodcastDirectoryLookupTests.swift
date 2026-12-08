import ABSApi
import Foundation
import PodcastFeeds
import TestSupport
import Testing

@Suite("Podcast directory lookup")
struct PodcastDirectoryLookupTests {
  @Test("asks Lookup for one podcast by ID in the link's store and redacts the ID from its route")
  func requestShape() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.found()))
    let client = PodcastDirectorySearchClient(httpClient: transport)

    _ = try await client.lookUpShow(id: "1537788786", storefront: "GB")

    let request = try #require(transport.requests.first)
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(request.method == .get)
    #expect(request.url.host == "itunes.apple.com")
    #expect(request.url.path == "/lookup")
    #expect(items.contains(URLQueryItem(name: "id", value: "1537788786")))
    #expect(items.contains(URLQueryItem(name: "entity", value: "podcast")))
    #expect(items.contains(URLQueryItem(name: "country", value: "gb")))
    #expect(request.headers == ["Accept": "application/json"])
    #expect(request.routeTemplate.contains("1537788786") == false)
    #expect(request.maximumResponseBytes == PodcastDirectorySearchClient.maximumResponseBytes)
  }

  @Test("sends no country when the link names no store")
  func noStorefront() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.found()))
    let client = PodcastDirectorySearchClient(httpClient: transport)

    _ = try await client.lookUpShow(id: "1537788786", storefront: nil)

    let request = try #require(transport.requests.first)
    let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(items.contains { $0.name == "country" } == false)
  }

  @Test("falls back to the device's storefront when the link names none")
  func deviceStorefront() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.found()))
    let client = PodcastDirectorySearchClient(httpClient: transport, storefront: "AU")

    _ = try await client.lookUpShow(id: "1537788786", storefront: nil)
    _ = try await client.lookUpShow(id: "1537788786", storefront: "gb")

    let countries = transport.requests.map { request in
      URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "country" }?.value
    }
    #expect(countries == ["au", "gb"])
  }

  @Test("returns the show with its feed URL")
  func found() async throws {
    let client = PodcastDirectorySearchClient(
      httpClient: FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.found())))

    let show = try await client.lookUpShow(id: "1537788786", storefront: "gb")

    #expect(show.feedURL == URL(string: "https://feeds.example/history.xml"))
    #expect(show.title == "The Rest Is History")
  }

  @Test(
    "an unknown ID, a show without a public feed, or a malformed ID is not found",
    arguments: [
      #"{"resultCount":0,"results":[]}"#,
      #"{"resultCount":1,"results":[{"collectionName":"Subscribers Only","trackCount":4}]}"#,
      #"{"resultCount":1,"results":[{"feedUrl":"file:///x.xml","collectionName":"Local"}]}"#,
    ])
  func notFound(body: String) async throws {
    let client = PodcastDirectorySearchClient(
      httpClient: FakeRedirectCustomizingHTTPClienting(
        fallback: .success(HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8)))))

    await #expect(throws: PodcastDirectorySearchError.showNotFound) {
      try await client.lookUpShow(id: "1537788786", storefront: nil)
    }
  }

  @Test("refuses an ID that is not a bounded run of digits without making a request")
  func malformedID() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.found()))
    let client = PodcastDirectorySearchClient(httpClient: transport)

    for id in ["", "12a", "1234567890123", "1&term=x"] {
      await #expect(throws: PodcastDirectorySearchError.showNotFound) {
        try await client.lookUpShow(id: id, storefront: nil)
      }
    }
    #expect(transport.requests.isEmpty)
  }

  @Test("coalesces simultaneous lookups of one show")
  func coalescing() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(fallback: .success(Self.found()))
    transport.gate.hold()
    let client = PodcastDirectorySearchClient(httpClient: transport)
    let first = Task { try await client.lookUpShow(id: "1537788786", storefront: "gb") }
    let second = Task { try await client.lookUpShow(id: "1537788786", storefront: "gb") }

    #expect(
      await waitUntil("the coalesced lookup request to arrive") {
        transport.requests.count == 1
      })
    transport.gate.release(nil)
    _ = try await first.value
    _ = try await second.value
    #expect(transport.requests.count == 1)
  }

  @Test("a rate-limited lookup backs off before asking again")
  func backoff() async throws {
    let transport = FakeRedirectCustomizingHTTPClienting(
      fallback: .success(HTTPResponse(statusCode: 429, headers: [:], body: Data())))
    let client = PodcastDirectorySearchClient(httpClient: transport)

    await #expect(throws: (any Error).self) {
      try await client.lookUpShow(id: "1537788786", storefront: nil)
    }
    await #expect {
      try await client.lookUpShow(id: "1537788786", storefront: nil)
    } throws: { error in
      if case PodcastDirectorySearchError.backoffActive = error { return true }
      return false
    }
    #expect(transport.requests.count == 1)
  }

  private static func found() -> HTTPResponse {
    let body = #"""
      {"resultCount":1,"results":[{"wrapperType":"track","kind":"podcast","collectionId":1537788786,"feedUrl":"https://feeds.example/history.xml","collectionName":"The Rest Is History","artistName":"Goalhanger","trackCount":600}]}
      """#
    return HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8))
  }
}
