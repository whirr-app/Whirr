import Foundation
import Persistence
import Testing

@testable import AppModel
@testable import SyncEngine

@Suite struct StorageBarPresentationTests {
  @Test func anOverLimitBarIsFullRatherThanClamped() {
    let breakdown = StorageBreakdown(
      audiobookBytes: 12_000_000_000, podcastBytes: 4_000_000_000, documentBytes: 2_000_000_000)

    let bar = StorageBarPresentation(breakdown: breakdown, ceilingBytes: 16_000_000_000)

    #expect(bar?.segments.map(\.category) == [.audiobooks, .podcasts, .documents])
    #expect(bar?.segments.map(\.fraction) == [12.0 / 18.0, 4.0 / 18.0, 2.0 / 18.0])
    #expect(bar?.segments.reduce(0) { $0 + $1.fraction } == 1)
  }
}
