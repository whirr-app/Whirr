import AppModel
import Persistence
import TestSupport
import Testing

@MainActor
struct VoiceQueueActionsTests {
  private let queue = FakeListeningQueueStoring()
  private let episodes = FakePodcastEpisodeIntents()
  private var actions: VoiceQueueActions {
    VoiceQueueActions(listeningQueue: queue, episodeIntents: episodes)
  }

  @Test func booksPreserveStoreResults() async throws {
    let identity = try #require(ListeningIdentity.audiobook(itemID: "book"))
    queue.stubAppendOutcomes([.alreadyQueued, .replaced])
    let next = try await actions.playNext(itemID: "book", episodeID: nil)
    let duplicate = try await actions.addToUpNext(itemID: "book", episodeID: nil)
    let replaced = try await actions.addToUpNext(itemID: "book", episodeID: nil)
    #expect(next == .appended)
    #expect(duplicate == .alreadyQueued)
    #expect(replaced == .replaced)
    #expect(queue.calls == [.insertNext(identity), .append(identity), .append(identity)])
    #expect(episodes.calls.isEmpty)
  }

  @Test(arguments: ["show", "rss:7"])
  func episodeUsesThePodcastBoundary(itemID: String) async throws {
    episodes.stubAppendOutcome(.alreadyQueued)
    let next = try await actions.playNext(itemID: itemID, episodeID: "ep")
    let duplicate = try await actions.addToUpNext(itemID: itemID, episodeID: "ep")
    #expect(next == .appended)
    #expect(duplicate == .alreadyQueued)
    #expect(episodes.calls == [.playNext(itemID, "ep"), .addToUpNext(itemID, "ep")])
    #expect(queue.calls.isEmpty)
  }

  @Test func aNativeShowWithoutAnEpisodeCannotBecomeABook() async {
    await #expect(throws: ListeningQueueStoreError.episodeIdentityRequired) {
      try await actions.addToUpNext(itemID: "rss:7", episodeID: nil)
    }
    #expect(queue.calls.isEmpty)
    #expect(episodes.calls.isEmpty)
  }

  @Test func queueWriteFailuresPropagateForBothLocations() async {
    queue.failNext()
    await #expect(throws: FakeListeningQueueStoring.Failure.self) {
      try await actions.playNext(itemID: "book", episodeID: nil)
    }
    episodes.stubBeforeCall { _ in throw ListeningQueueStoreError.episodeNotFound }
    await #expect(throws: ListeningQueueStoreError.episodeNotFound) {
      try await actions.addToUpNext(itemID: "show", episodeID: "gone")
    }
  }
}
