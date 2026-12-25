import ABSApi
import Foundation

/// One accountless directory hit. Its artwork URLs are ADR 0004 class 4 directory thumbnails.
public struct PodcastDirectoryResult: Sendable, Equatable, Identifiable {
  public var id: URL { feedURL }
  public let feedURL: URL
  public let title: String
  public let author: String?
  public let artworkURL: URL?
  /// The directory's 600-pixel image, for a detail header. Same provenance as `artworkURL`.
  public let largeArtworkURL: URL?
  public let episodeCount: Int?
  /// The directory's primary genre name, as the storefront spells it.
  public let genre: String?

  public init(
    feedURL: URL, title: String, author: String?, artworkURL: URL?, largeArtworkURL: URL? = nil,
    episodeCount: Int?, genre: String? = nil
  ) {
    self.feedURL = feedURL
    self.title = title
    self.author = author
    self.artworkURL = artworkURL
    self.largeArtworkURL = largeArtworkURL
    self.episodeCount = episodeCount
    self.genre = genre
  }
}

extension PodcastDirectoryResult {
  /// The directory's own image at the size a full-bleed header draws, or nil when the large image
  /// is not one the directory's image host can resize.
  ///
  /// The iTunes image host serves one master at the size the final path segment names, so this is
  /// the image the search returned, not a new source (ADR 0004 class 4, amended 2026-09-29).
  /// 600px is half what a full-width header needs on a 3x phone. Anything other than that host's
  /// `600x600bb.<ext>` form is left alone, and a caller falls back to `largeArtworkURL` when this
  /// fetch fails.
  public var heroArtworkURL: URL? {
    guard let largeArtworkURL, largeArtworkURL.query == nil, largeArtworkURL.fragment == nil,
      let host = largeArtworkURL.host?.lowercased(),
      host == "mzstatic.com" || host.hasSuffix(".mzstatic.com")
    else { return nil }
    let name = largeArtworkURL.lastPathComponent
    let sizePrefix = "600x600bb."
    guard name.hasPrefix(sizePrefix) else { return nil }
    let fileExtension = name.dropFirst(sizePrefix.count)
    guard fileExtension.isEmpty == false, fileExtension.allSatisfy(\.isLetter) else { return nil }
    return largeArtworkURL.deletingLastPathComponent()
      .appendingPathComponent("1200x1200bb.\(fileExtension)")
  }
}

/// One episode hit from a directory episode search. It carries no enclosure: an episode response's
/// `previewUrl` is the publisher's own episode file, and ADR 0004 forbids streaming, downloading or
/// fetching artwork for a feed that is only being previewed, so an episode result is followed
/// through its show's preview.
public struct PodcastDirectoryEpisodeResult: Sendable, Equatable, Identifiable {
  public let feedURL: URL
  public let showTitle: String
  public let title: String
  public let publishedAt: Date?
  /// Length in seconds, when the directory states one.
  public let duration: TimeInterval?
  public let artworkURL: URL?
  public let episodeGuid: String?

  public init(
    feedURL: URL, showTitle: String, title: String, publishedAt: Date?, duration: TimeInterval?,
    artworkURL: URL?, episodeGuid: String?
  ) {
    self.feedURL = feedURL
    self.showTitle = showTitle
    self.title = title
    self.publishedAt = publishedAt
    self.duration = duration
    self.artworkURL = artworkURL
    self.episodeGuid = episodeGuid
  }

  /// A result is identified by its feed and GUID; without a GUID, by its feed and title. The feed
  /// is in both because a network cross-posts one episode, GUID and all, to several shows. Episode
  /// searches deduplicate by the same key.
  public var id: String {
    if let episodeGuid { return "guid:\(feedURL.absoluteString)|\(episodeGuid)" }
    return "feed:\(feedURL.absoluteString)|\(title)"
  }
}

/// The English names of Apple's top-level podcast genres, in the order chips show them. A genre
/// search sends one of these exactly: English names resolve to a storefront's own localised genre
/// (verified for `fr` and `de` on 2026-12-08), so no per-storefront list or runtime genre-tree
/// request is needed. Because the set is fixed, the genre is the one directory query value that may
/// appear in logs unredacted (ADR 0004 class 3).
public enum PodcastDirectoryGenre {
  public static let names: [String] = [
    "Arts", "Business", "Comedy", "Education", "Fiction", "Government", "Health & Fitness",
    "History", "Kids & Family", "Leisure", "Music", "News", "Religion & Spirituality", "Science",
    "Society & Culture", "Sports", "Technology", "True Crime", "TV & Film",
  ]
}

public enum PodcastDirectorySearchError: Error, Sendable, Equatable {
  case emptyQuery
  case queryTooLong
  case invalidResponse
  case backoffActive(retryAfter: Date)
  /// The directory has no show with that ID, or lists it without a public feed URL.
  case showNotFound
  /// A genre outside `PodcastDirectoryGenre.names`. Only the fixed list may be logged unredacted,
  /// so anything else is refused before a request is built.
  case unknownGenre
}

public protocol PodcastDirectorySearching: Sendable {
  func search(term: String) async throws -> [PodcastDirectoryResult]
  /// Shows in one of `PodcastDirectoryGenre.names`, relevance-ordered.
  func searchShows(genre: String) async throws -> [PodcastDirectoryResult]
  func searchEpisodes(term: String) async throws -> [PodcastDirectoryEpisodeResult]
  /// Resolves a show the user pasted a link to (`DirectoryShowLink`) into its directory entry.
  /// `storefront` is the store the link names; a store-limited show may not resolve without it.
  func lookUpShow(id: String, storefront: String?) async throws -> PodcastDirectoryResult
}

public struct NoOpPodcastDirectorySearch: PodcastDirectorySearching {
  public init() {}
  public func search(term: String) async throws -> [PodcastDirectoryResult] { [] }
  public func searchShows(genre _: String) async throws -> [PodcastDirectoryResult] { [] }
  public func searchEpisodes(term _: String) async throws -> [PodcastDirectoryEpisodeResult] { [] }
  public func lookUpShow(id: String, storefront: String?) async throws -> PodcastDirectoryResult {
    throw PodcastDirectorySearchError.showNotFound
  }
}

/// Keyless iTunes Search and Lookup API transport, isolated from every ABS pool and credential
/// path. Lookup shares search's session, gate, coalescing, backoff and byte cap (ADR 0004 class 3).
public actor PodcastDirectorySearchClient: PodcastDirectorySearching {
  public static let maximumInFlightSearches = 4
  public static let maximumResponseBytes = 2 * 1024 * 1024
  public static let maximumResults = 25
  public static let maximumQueryCharacters = 200
  public static let maximumResultStringBytes = 4 * 1024
  public static let maximumGenreBytes = 64

  private struct ResponseEnvelope: Decodable {
    let results: [WireResult]
  }

  private struct WireResult: Decodable {
    let feedUrl: String?
    let collectionName: String?
    let artistName: String?
    let artworkUrl100: String?
    let artworkUrl600: String?
    let trackCount: Int?
    let primaryGenreName: String?
  }

  private struct EpisodeResponseEnvelope: Decodable {
    let results: [WireEpisode]
  }

  private struct WireEpisode: Decodable {
    let feedUrl: String?
    let collectionName: String?
    let trackName: String?
    let releaseDate: String?
    let trackTimeMillis: Int?
    let artworkUrl100: String?
    let episodeGuid: String?
    // `episodeUrl` and `previewUrl` are deliberately not declared: in an episode response
    // `previewUrl` equals the publisher's enclosure, and no directory response may reach
    // playback or download (ADR 0004 class 3).
  }

  /// Both queries share one pool so one flight table, one backoff table and the one gate cover
  /// every directory request. Their URLs differ by entity, so a show flight and an episode flight
  /// never coalesce with each other.
  private enum Payload: Sendable {
    case shows([PodcastDirectoryResult])
    case episodes([PodcastDirectoryEpisodeResult])
  }

  private let httpClient: any RedirectCustomizingHTTPClienting
  private let now: @Sendable () -> Date
  private let randomUnit: @Sendable () -> Double
  private let gate: ServerRequestGate
  /// Lowercase two-letter storefront sent as `country`; nil sends none and Apple answers from US.
  private let storefront: String?
  private let logger = RedactingHTTPLogger()
  private var pool: URLFlightPool<URL, Payload>
  /// Callers holding an in-flight request, for coalescing tests.
  var flightWaiterCountForTesting: Int { pool.waiterCount }
  /// Genre results live for the client's lifetime only: no genre browse survives a relaunch, and
  /// a second tap of the same chip sends no request.
  private var genreCache: [String: [PodcastDirectoryResult]] = [:]

  /// Production directory traffic owns a separate ephemeral URLSession from ABS and feed fetches.
  /// The injected initializer below remains the deterministic transport seam for tests.
  /// The storefront follows the device's Region setting, not the App Store account's, which an app
  /// cannot read without StoreKit.
  public init(now: @escaping @Sendable () -> Date = Date.init) {
    self.init(
      httpClient: PodcastDirectoryHTTPTransport.shared,
      storefront: Self.storefront(forRegion: Locale.current.region?.identifier), now: now)
  }

  public init(
    httpClient: any RedirectCustomizingHTTPClienting,
    storefront: String? = nil,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.init(
      httpClient: httpClient, storefront: storefront, now: now,
      randomUnit: { Double.random(in: 0...1) })
  }

  init(
    httpClient: any RedirectCustomizingHTTPClienting,
    storefront: String?,
    now: @escaping @Sendable () -> Date,
    randomUnit: @escaping @Sendable () -> Double
  ) {
    self.httpClient = httpClient
    self.storefront = storefront.flatMap(Self.storefront(forRegion:))
    self.now = now
    self.randomUnit = randomUnit
    pool = URLFlightPool(now: now, randomUnit: randomUnit)
    gate = ServerRequestGate(maximumConcurrent: Self.maximumInFlightSearches)
  }

  public func search(term: String) async throws -> [PodcastDirectoryResult] {
    let trimmed = try Self.validatedTerm(term)
    let url = try Self.searchURL(term: trimmed, entity: "podcast", storefront: storefront)
    let payload = try await fetch(
      url: url,
      routeTemplate:
        "/search?media=podcast&entity=podcast&limit={limit}&country={cc}&term={redacted}",
      decode: Self.decodeShows)
    guard case .shows(let results) = payload else { throw PodcastDirectorySearchError.invalidResponse }
    return results
  }

  /// A genre from the fixed list only. The list is also what lets the genre appear in the route
  /// template unredacted, so a value outside it is refused before a URL exists.
  public func searchShows(genre: String) async throws -> [PodcastDirectoryResult] {
    let trimmed = genre.trimmingCharacters(in: .whitespacesAndNewlines)
    guard PodcastDirectoryGenre.names.contains(trimmed) else {
      throw PodcastDirectorySearchError.unknownGenre
    }
    if let cached = genreCache[trimmed] { return cached }
    let url = try Self.searchURL(
      term: trimmed, entity: "podcast", attribute: "genreIndex", storefront: storefront)
    let payload = try await fetch(
      url: url,
      routeTemplate:
        "/search?media=podcast&entity=podcast&attribute=genreIndex&limit={limit}&country={cc}&term={genre}",
      decode: Self.decodeShows)
    guard case .shows(let results) = payload else { throw PodcastDirectorySearchError.invalidResponse }
    genreCache[trimmed] = results
    return results
  }

  public func searchEpisodes(term: String) async throws -> [PodcastDirectoryEpisodeResult] {
    let trimmed = try Self.validatedTerm(term)
    let url = try Self.searchURL(
      term: trimmed, entity: "podcastEpisode", storefront: storefront)
    let payload = try await fetch(
      url: url,
      routeTemplate:
        "/search?media=podcast&entity=podcastEpisode&limit={limit}&country={cc}&term={redacted}",
      decode: Self.decodeEpisodes)
    guard case .episodes(let results) = payload else {
      throw PodcastDirectorySearchError.invalidResponse
    }
    return results
  }

  /// The link's own store wins, since a store-limited show may not resolve elsewhere; without one
  /// the device's storefront applies, as it does for search.
  public func lookUpShow(id: String, storefront: String?) async throws -> PodcastDirectoryResult {
    let url = try Self.lookupURL(
      id: id, storefront: storefront.flatMap(Self.storefront(forRegion:)) ?? self.storefront)
    let payload = try await fetch(
      url: url, routeTemplate: "/lookup?id={redacted}&entity=podcast&country={cc}",
      decode: Self.decodeShows)
    guard case .shows(let results) = payload, let show = results.first else {
      throw PodcastDirectorySearchError.showNotFound
    }
    return show
  }

  private static func validatedTerm(_ term: String) throws -> String {
    let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.isEmpty == false else { throw PodcastDirectorySearchError.emptyQuery }
    guard trimmed.count <= maximumQueryCharacters else {
      throw PodcastDirectorySearchError.queryTooLong
    }
    return trimmed
  }

  private func fetch(
    url: URL, routeTemplate: String, decode: @escaping @Sendable (Data) throws -> Payload
  ) async throws -> Payload {
    if let retryAfter = pool.backoffRetryAfter(for: url) {
      throw PodcastDirectorySearchError.backoffActive(retryAfter: retryAfter)
    }

    let waiterID = UUID()
    let task = joinOrStart(
      url: url, routeTemplate: routeTemplate, waiterID: waiterID, decode: decode)
    return try await withTaskCancellationHandler {
      do {
        let result = try await task.value
        let cancelled = Task.isCancelled
        finish(url: url, waiterID: waiterID, cancelling: cancelled, result: .success(result))
        if cancelled { throw CancellationError() }
        return result
      } catch {
        let cancelled = Task.isCancelled || error is CancellationError
        finish(url: url, waiterID: waiterID, cancelling: cancelled, result: .failure(error))
        if Task.isCancelled { throw CancellationError() }
        throw error
      }
    } onCancel: {
      Task { await self.finish(url: url, waiterID: waiterID, cancelling: true, result: nil) }
    }
  }

  private func joinOrStart(
    url: URL, routeTemplate: String, waiterID: UUID,
    decode: @escaping @Sendable (Data) throws -> Payload
  ) -> Task<Payload, Error> {
    let client = httpClient
    let gate = gate
    let logger = logger
    return pool.joinOrStart(key: url, waiterID: waiterID) {
      Task {
        let request = HTTPRequest(
          method: .get, url: url,
          headers: ["Accept": "application/json"], body: nil,
          routeTemplate: routeTemplate,
          transportClass: .ordinaryAPI, maximumResponseBytes: Self.maximumResponseBytes)
        let started = Date()
        do {
          let response = try await gate.withPermit {
            try Task.checkCancellation()
            return try await client.send(request, redirectHandler: FeedRedirectHandler())
          }
          guard (200..<300).contains(response.statusCode) else {
            throw APIError.fromHTTPStatus(response.statusCode)
          }
          let payload: Payload
          do {
            payload = try decode(response.body)
          } catch {
            throw PodcastDirectorySearchError.invalidResponse
          }
          await logger.record(
            request: request, response: response, duration: Date().timeIntervalSince(started),
            requestID: nil)
          return payload
        } catch {
          await logger.recordFailure(
            request: request, duration: Date().timeIntervalSince(started), requestID: nil)
          throw error
        }
      }
    }
  }

  private func finish(
    url: URL, waiterID: UUID, cancelling: Bool,
    result: Result<Payload, Error>?
  ) {
    pool.finish(key: url, url: url, waiterID: waiterID, cancelling: cancelling, result: result)
  }

  /// A region code usable as an iTunes storefront: two ASCII letters, lowercased. UN M.49 numeric
  /// regions such as "001" have no storefront.
  public static func storefront(forRegion region: String?) -> String? {
    guard let region, region.count == 2,
      region.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.letters.contains($0) })
    else { return nil }
    return region.lowercased()
  }

  private static func searchURL(
    term: String, entity: String, attribute: String? = nil, storefront: String?
  ) throws -> URL {
    var components = URLComponents()
    components.scheme = "https"
    components.host = "itunes.apple.com"
    components.path = "/search"
    var items = [
      URLQueryItem(name: "media", value: "podcast"),
      URLQueryItem(name: "entity", value: entity),
    ]
    if let attribute {
      items.append(URLQueryItem(name: "attribute", value: attribute))
    }
    items.append(URLQueryItem(name: "limit", value: String(maximumResults)))
    if let storefront {
      items.append(URLQueryItem(name: "country", value: storefront))
    }
    items.append(URLQueryItem(name: "term", value: term))
    components.queryItems = items
    guard let url = components.url else { throw PodcastDirectorySearchError.invalidResponse }
    return url
  }

  /// `id` arrives already validated by `DirectoryShowLink`; it is re-checked here because the
  /// protocol is public and the value becomes a query parameter.
  /// `storefront` arrives already normalised by `storefront(forRegion:)`.
  private static func lookupURL(id: String, storefront: String?) throws -> URL {
    guard id.isEmpty == false, id.count <= DirectoryShowLink.maximumIDDigits,
      id.allSatisfy({ $0.isASCII && $0.isNumber })
    else { throw PodcastDirectorySearchError.showNotFound }
    var components = URLComponents()
    components.scheme = "https"
    components.host = "itunes.apple.com"
    components.path = "/lookup"
    var items = [
      URLQueryItem(name: "id", value: id),
      URLQueryItem(name: "entity", value: "podcast"),
    ]
    if let storefront {
      items.append(URLQueryItem(name: "country", value: storefront))
    }
    components.queryItems = items
    guard let url = components.url else { throw PodcastDirectorySearchError.invalidResponse }
    return url
  }

  /// A throw here becomes `invalidResponse` in `joinOrStart`.
  private static func decodeShows(_ body: Data) throws -> Payload {
    let envelope = try JSONDecoder().decode(ResponseEnvelope.self, from: body)
    return .shows(showResults(from: envelope.results))
  }

  private static func decodeEpisodes(_ body: Data) throws -> Payload {
    let envelope = try JSONDecoder().decode(EpisodeResponseEnvelope.self, from: body)
    return .episodes(episodeResults(from: envelope.results))
  }

  private static func showResults(from wireResults: [WireResult]) -> [PodcastDirectoryResult] {
    var seen = Set<URL>()
    var results: [PodcastDirectoryResult] = []
    for wire in wireResults {
      guard results.count < maximumResults else { break }
      guard let rawFeedURL = wire.feedUrl, let endpoint = FeedEndpoint(string: rawFeedURL) else {
        continue
      }
      guard rawFeedURL.utf8.count <= maximumResultStringBytes else { continue }
      guard seen.insert(endpoint.url).inserted else { continue }
      let title = wire.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard title.isEmpty == false, title.utf8.count <= maximumResultStringBytes else { continue }
      let author = wire.artistName?.trimmingCharacters(in: .whitespacesAndNewlines)
      let boundedAuthor = author.flatMap {
        $0.utf8.count <= maximumResultStringBytes && $0.isEmpty == false ? $0 : nil
      }
      let artworkURL = wire.artworkUrl100.flatMap(boundedHTTPURL)
      let largeArtworkURL = wire.artworkUrl600.flatMap(boundedHTTPURL)
      let genre = wire.primaryGenreName?.trimmingCharacters(in: .whitespacesAndNewlines)
      let boundedGenre = genre.flatMap {
        $0.utf8.count <= maximumGenreBytes && $0.isEmpty == false ? $0 : nil
      }
      results.append(
        PodcastDirectoryResult(
          feedURL: endpoint.url, title: title,
          author: boundedAuthor,
          artworkURL: artworkURL,
          largeArtworkURL: largeArtworkURL,
          episodeCount: wire.trackCount.map { max(0, $0) },
          genre: boundedGenre))
    }
    return results
  }

  /// The mapped result has nowhere to put an enclosure (ADR 0004 class 3); `previewUrl` in this
  /// response is the publisher's file, not an Apple-hosted teaser.
  private static func episodeResults(from wireResults: [WireEpisode]) -> [PodcastDirectoryEpisodeResult] {
    var seen = Set<String>()
    var results: [PodcastDirectoryEpisodeResult] = []
    for wire in wireResults {
      guard results.count < maximumResults else { break }
      guard let rawFeedURL = wire.feedUrl, rawFeedURL.utf8.count <= maximumResultStringBytes,
        let endpoint = FeedEndpoint(string: rawFeedURL),
        let showTitle = boundedText(wire.collectionName),
        let title = boundedText(wire.trackName)
      else { continue }
      let publishedAt = boundedText(wire.releaseDate).flatMap(FeedValueParsing.pubDate)
      let duration = wire.trackTimeMillis.flatMap {
        $0 > 0 ? TimeInterval($0) / 1000 : nil
      }
      let episode = PodcastDirectoryEpisodeResult(
        feedURL: endpoint.url, showTitle: showTitle, title: title, publishedAt: publishedAt,
        duration: duration, artworkURL: wire.artworkUrl100.flatMap(boundedHTTPURL),
        episodeGuid: boundedText(wire.episodeGuid))
      guard seen.insert(episode.id).inserted else { continue }
      results.append(episode)
    }
    return results
  }

  private static func boundedText(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let trimmed, trimmed.isEmpty == false,
      trimmed.utf8.count <= maximumResultStringBytes
    else { return nil }
    return trimmed
  }

  private static func boundedHTTPURL(_ string: String) -> URL? {
    string.utf8.count <= maximumResultStringBytes ? validHTTPURL(string) : nil
  }

  private static func validHTTPURL(_ string: String) -> URL? {
    guard let url = URL(string: string), url.user == nil, url.password == nil,
      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.host?.isEmpty == false
    else { return nil }
    return url
  }
}

private enum PodcastDirectoryHTTPTransport {
  static let shared: any RedirectCustomizingHTTPClienting = URLSessionHTTPClient(
    session: URLSessionHTTPClient.makeDedicatedSession(for: .ordinaryAPI))
}
