import ABSApi
import AppModel
import DesignSystem
import Foundation
import Persistence
import Testing

@testable import Whirr

/// The queue takes its colour from one anchor cover, never from its presenter (UN.2).
@Suite("Up Next wash and tint")
struct ListeningQueueSheetWashTests {
  private typealias Presentation = ListeningQueueSheetPresentation

  private static func rows(tombstoneFirst: Bool = false) -> [ListeningQueueViewPresentation.Row] {
    ListeningQueueViewPresentation.rows([
      ListeningQueueItem(
        id: 1, position: 0, identity: ListeningIdentity.audiobook(itemID: "gone")!,
        primaryTitle: "Gone", secondaryTitle: "", category: .audiobook,
        isTombstone: tombstoneFirst),
      ListeningQueueItem(
        id: 2, position: 1,
        identity: ListeningIdentity.podcastEpisode(itemID: "show", episodeID: "e")!,
        primaryTitle: "Episode", secondaryTitle: "Show", category: .podcast, isTombstone: false),
    ])
  }

  @Test("the playing item's cover anchors the queue")
  func nowPlayingAnchors() {
    let anchor = Presentation.washAnchor(
      nowPlayingItemID: "playing", nowPlayingSource: nil, rows: Self.rows())
    #expect(anchor?.itemID == "playing")
  }

  @Test("with nothing loaded, the first live row anchors it")
  func nextRowAnchors() {
    #expect(
      Presentation.washAnchor(nowPlayingItemID: nil, nowPlayingSource: nil, rows: Self.rows())?
        .itemID == "gone")
    #expect(
      Presentation.washAnchor(
        nowPlayingItemID: nil, nowPlayingSource: nil, rows: Self.rows(tombstoneFirst: true))?
        .itemID == "show")
  }

  @Test("an empty, idle queue has no anchor")
  func noAnchor() {
    #expect(Presentation.washAnchor(nowPlayingItemID: nil, nowPlayingSource: nil, rows: []) == nil)
  }

  @Test("a cover with an accent tints the queue; none, or a neutral wash, falls to neutral ink")
  func accentSource() {
    let wash = CoverWash.from(hue: 0.6, saturation: 0.7, brightness: 0.6)
    #expect(Presentation.accentSource(for: wash) == .cover)
    #expect(Presentation.accentSource(for: .neutral) == .neutralInk)
    #expect(Presentation.accentSource(for: nil) == .neutralInk)
  }
}
