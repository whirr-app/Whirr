import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

@Suite struct PodcastShowModelContinueTests {
  @MainActor
  @Test("the model holds the show's Continue episode and drops it on moving to another show")
  func followsTheObservedContinueEpisode() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: "rss:7", reading: reading)
    #expect(model.continueEpisodeID == nil)

    reading.pushContinueEpisodeID("ep-2", itemID: "rss:7")
    #expect(await waitUntil("the id arrives") { model.continueEpisodeID == "ep-2" })

    reading.pushContinueEpisodeID(nil, itemID: "rss:7")
    #expect(await waitUntil("a finished episode clears it") { model.continueEpisodeID == nil })

    reading.pushContinueEpisodeID("ep-3", itemID: "rss:7")
    #expect(await waitUntil("the next one arrives") { model.continueEpisodeID == "ep-3" })
    model.show(itemID: "rss:8")
    #expect(model.continueEpisodeID == nil)
    reading.pushContinueEpisodeID("other", itemID: "rss:8")
    #expect(await waitUntil("the new show's id arrives") { model.continueEpisodeID == "other" })
  }
}
