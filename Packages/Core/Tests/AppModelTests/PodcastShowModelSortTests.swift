import Foundation
import Persistence
import TestSupport
import Testing

@testable import AppModel

@Suite struct PodcastShowModelSortTests {
  private static let rss = "rss:7"

  @MainActor
  @Test("a native show reports its effective order and website from the observed facts")
  func observesFacts() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: Self.rss, reading: reading)
    #expect(model.sortOrder == nil)

    let site = URL(string: "https://example.com/show")
    reading.pushShowFacts(
      PodcastShowFacts(storedSortOrder: nil, isSerial: true, websiteURL: site), itemID: Self.rss)
    #expect(await waitUntil("facts arrive") { model.sortOrder == .oldestFirst })
    #expect(model.websiteURL == site)

    reading.pushShowFacts(
      PodcastShowFacts(storedSortOrder: .newestFirst, isSerial: true, websiteURL: site),
      itemID: Self.rss)
    #expect(await waitUntil("stored choice wins") { model.sortOrder == .newestFirst })
  }

  @MainActor
  @Test("the synchronous baseline is read before the observation answers")
  func firstFrameBaseline() {
    let reading = FakePodcastReading()
    reading.stubShowFacts(
      PodcastShowFacts(storedSortOrder: .oldestFirst, isSerial: false, websiteURL: nil),
      itemID: Self.rss)
    let model = PodcastShowModel(itemID: Self.rss, reading: reading)
    #expect(model.sortOrder == .oldestFirst)
  }

  @MainActor
  @Test("a server show has no facts, so no sort control")
  func serverShowHasNoSort() async {
    let reading = FakePodcastReading()
    let writing = SortWriting()
    let model = PodcastShowModel(itemID: "abs:li_1", reading: reading, settingsWriting: writing)
    reading.pushShowFacts(nil, itemID: "abs:li_1")
    await model.setSortOrder(.oldestFirst)
    #expect(await writing.writes.isEmpty)
  }

  @MainActor
  @Test("choosing an order writes it for the show; choosing the current order writes nothing")
  func writesChoice() async {
    let reading = FakePodcastReading()
    let writing = SortWriting()
    let model = PodcastShowModel(itemID: Self.rss, reading: reading, settingsWriting: writing)
    reading.pushShowFacts(
      PodcastShowFacts(storedSortOrder: nil, isSerial: false, websiteURL: nil), itemID: Self.rss)
    #expect(await waitUntil("facts arrive") { model.sortOrder == .newestFirst })

    await model.setSortOrder(.newestFirst)
    #expect(await writing.writes.isEmpty)

    await model.setSortOrder(.oldestFirst)
    #expect(await writing.writes == [.init(itemID: Self.rss, order: .oldestFirst)])
    #expect(model.actionErrorMessage == nil)
  }

  @MainActor
  @Test("a failed write reports the action error")
  func failedWriteReports() async {
    let reading = FakePodcastReading()
    let writing = SortWriting(fails: true)
    let model = PodcastShowModel(itemID: Self.rss, reading: reading, settingsWriting: writing)
    reading.pushShowFacts(
      PodcastShowFacts(storedSortOrder: nil, isSerial: false, websiteURL: nil), itemID: Self.rss)
    #expect(await waitUntil("facts arrive") { model.sortOrder != nil })

    await model.setSortOrder(.oldestFirst)
    #expect(model.actionErrorMessage == PodcastCopy.actionFailed)
  }

  @MainActor
  @Test("showing another item drops the previous show's facts")
  func showResetsFacts() async {
    let reading = FakePodcastReading()
    let model = PodcastShowModel(itemID: Self.rss, reading: reading)
    reading.pushShowFacts(
      PodcastShowFacts(storedSortOrder: .oldestFirst, isSerial: false, websiteURL: nil),
      itemID: Self.rss)
    #expect(await waitUntil("facts arrive") { model.sortOrder != nil })

    model.show(itemID: "abs:li_1")
    #expect(model.sortOrder == nil)
  }
}

private actor SortWriting: PodcastSettingsWriting {
  struct Write: Equatable {
    let itemID: String
    let order: RSSEpisodeSortOrder?
  }
  struct Failure: Error {}

  private(set) var writes: [Write] = []
  private let fails: Bool

  init(fails: Bool = false) { self.fails = fails }

  func setShowEpisodeSortOrder(itemID: String, order: RSSEpisodeSortOrder?) async throws {
    if fails { throw Failure() }
    writes.append(Write(itemID: itemID, order: order))
  }

  func setGlobalAutoDownloadEnabled(_ enabled: Bool) async throws {}
  func setGlobalKeepLatestCount(_ count: Int) async throws {}
  func setGlobalDeleteAfterPlayed(_ enabled: Bool) async throws {}
  func setGlobalAllowCellularAutoDownload(_ enabled: Bool) async throws {}
  func setShowAutoDownloadOverride(
    itemID: String, override: PodcastShowAutoDownloadOverride
  ) async throws {}
  func setShowKeepLatestOverride(itemID: String, count: Int?) async throws {}
  func setShowDeleteAfterPlayedOverride(itemID: String, enabled: Bool?) async throws {}
  func setShowIncludeInLatest(itemID: String, enabled: Bool) async throws {}
}
