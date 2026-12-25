import Foundation
import Persistence
import Testing

/// `RSSSearchReading`'s fake. Answers from per-query stubs (`setShows`, `setEpisodes`), paging the
/// stubbed episode list by `limit` and `offset` as the real reading does, and records every call.
///
/// `hold(query:)` parks the episode search for one query until `release(query:)`, and the parked
/// call keeps waiting if its task is cancelled, as a database read would. That lets a test settle
/// a newer query first and then let the older one answer late.
public final class FakeRSSSearchReading: RSSSearchReading, @unchecked Sendable {
  public enum Call: Sendable, Equatable {
    case shows(query: String, limit: Int, offset: Int)
    case episodes(query: String, limit: Int, offset: Int)
  }

  public let recorder = CallRecorder<Call>(label: "FakeRSSSearchReading")

  private struct Stubs {
    var shows: [String: [ItemSummary]] = [:]
    var episodes: [String: [RSSSearchEpisode]] = [:]
    var gates: [String: TestGate<Void>] = [:]
  }

  private let stubs = Locked(Stubs())

  public init() {}

  public func setShows(_ shows: [ItemSummary], for query: String) {
    stubs.withValue { $0.shows[query] = shows }
  }

  public func setEpisodes(_ episodes: [RSSSearchEpisode], for query: String) {
    stubs.withValue { $0.episodes[query] = episodes }
  }

  /// Parks the next episode searches for `query` until `release(query:)`.
  public func hold(query: String) {
    gate(for: query).hold()
  }

  public func release(query: String) {
    gate(for: query).release()
  }

  /// Waits for an episode search for `query` to be parked.
  public func waitUntilParked(query: String) async {
    await gate(for: query).waitUntilParked()
  }

  public func searchShows(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<ItemSummary>
  {
    recorder.record(.shows(query: query, limit: limit, offset: offset))
    let all = stubs.value.shows[query] ?? []
    return Self.page(all, limit: limit, offset: offset)
  }

  public func searchEpisodes(query: String, limit: Int, offset: Int) async throws
    -> RSSSearchPage<RSSSearchEpisode>
  {
    recorder.record(.episodes(query: query, limit: limit, offset: offset))
    await gate(for: query).pass()
    let all = stubs.value.episodes[query] ?? []
    return Self.page(all, limit: limit, offset: offset)
  }

  private func gate(for query: String) -> TestGate<Void> {
    stubs.withValue { stubs in
      if let existing = stubs.gates[query] { return existing }
      let gate = TestGate<Void>(label: "FakeRSSSearchReading.episodes(\(query))", ignoresCancellation: true)
      stubs.gates[query] = gate
      return gate
    }
  }

  private static func page<Row: Sendable & Equatable>(
    _ all: [Row], limit: Int, offset: Int
  ) -> RSSSearchPage<Row> {
    let slice = all.dropFirst(offset).prefix(limit)
    return RSSSearchPage(rows: Array(slice), hasMore: all.count > offset + limit)
  }
}
