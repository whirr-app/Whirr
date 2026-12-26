import Foundation
import Testing

@testable import WatchProtocol

/// The playing report gains an optional native field beside the ABS-only `selection` (ADR 0019
/// decision 3). Old reports must decode unchanged.
struct WatchPlayingReportTests {
  private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

  @Test func anOlderReportWithoutANativeFieldDecodesAsNil() throws {
    let legacy = try WatchPlayingReport(
      accountStamp: WatchProtocolFixtures.accountStamp(),
      selection: WatchABSSelection(itemID: "book", episodeID: nil), playing: true, observedAt: now)
    var object = try #require(JSONSerialization.jsonObject(with: WatchWireCodec.encode(legacy)) as? [String: Any])
    #expect(object["nativeSelection"] == nil)
    object.removeValue(forKey: "nativeSelection")
    let decoded = try WatchWireCodec.decode(
      WatchPlayingReport.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(decoded == legacy)
    #expect(decoded.nativeSelection == nil)
    #expect(decoded.selection?.itemID == "book")
  }

  @Test func aNativeOnlyPlayingReportRoundTrips() throws {
    let report = try WatchPlayingReport(
      accountStamp: WatchProtocolFixtures.accountStamp(), selection: nil, playing: true, observedAt: now,
      nativeSelection: WatchNativeSelection(feedID: "feed", episodeID: "episode"))
    let decoded = try WatchProtocolFixtures.roundTrip(report)
    #expect(decoded == report)
    #expect(decoded.selection == nil)
    #expect(decoded.nativeSelection?.feedID == "feed")
    #expect(decoded.isPlaying(for: WatchProtocolFixtures.accountStamp(), at: now))
  }

  @Test func theExistingInitialiserSignatureIsUnchanged() throws {
    // The new parameter is trailing with a default, so every existing call site is unchanged.
    let report = try WatchPlayingReport(
      accountStamp: WatchProtocolFixtures.accountStamp(), selection: nil, playing: false, observedAt: now)
    #expect(report.nativeSelection == nil)
    #expect(try WatchWireCodec.encode(report).count <= WatchPlayingReport.maxWireBytes)
  }

  @Test func thePlaceAPausedWatchLeftTheTitleAtRoundTripsAndIsOptional() throws {
    let report = try left(position: 61.5, listenedAt: now)
    #expect(try WatchProtocolFixtures.roundTrip(report) == report)
    var object = try #require(JSONSerialization.jsonObject(with: WatchWireCodec.encode(report)) as? [String: Any])
    object.removeValue(forKey: "positionSeconds")
    object.removeValue(forKey: "lastListenedAt")
    let older = try WatchWireCodec.decode(WatchPlayingReport.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(older.positionSeconds == nil && older.lastListenedAt == nil && older.selection == report.selection)
  }

  @Test func aPlaceNeedsADateATitleAndAWatchThatIsNotPlaying() {
    #expect(throws: WatchHandoffError.invalidValue) { try left(position: 61.5, listenedAt: nil) }
    #expect(throws: WatchHandoffError.invalidValue) { try left(position: nil, listenedAt: now) }
    #expect(throws: WatchHandoffError.invalidValue) { try left(position: -1, listenedAt: now) }
    #expect(throws: WatchHandoffError.invalidValue) { try left(position: .infinity, listenedAt: now) }
    #expect(throws: WatchHandoffError.invalidValue) { try left(position: 61.5, listenedAt: now, playing: true) }
    #expect(throws: WatchHandoffError.invalidValue) { try left(position: 61.5, listenedAt: now, item: nil) }
  }

  private func left(
    position: Double?, listenedAt: Date?, playing: Bool = false, item: String? = "book"
  ) throws -> WatchPlayingReport {
    try WatchPlayingReport(
      accountStamp: WatchProtocolFixtures.accountStamp(),
      selection: item.map { try WatchABSSelection(itemID: $0, episodeID: nil) }, playing: playing, observedAt: now,
      positionSeconds: position, lastListenedAt: listenedAt)
  }

  @Test func bothSelectionsAtOnceAreRefused() throws {
    #expect(throws: WatchHandoffError.invalidValue) {
      try WatchPlayingReport(
        accountStamp: WatchProtocolFixtures.accountStamp(),
        selection: WatchABSSelection(itemID: "book", episodeID: nil), playing: true, observedAt: now,
        nativeSelection: WatchNativeSelection(feedID: "feed", episodeID: "episode"))
    }
  }

  @Test func playingWithNeitherSelectionIsRefused() throws {
    #expect(throws: WatchHandoffError.invalidValue) {
      try WatchPlayingReport(
        accountStamp: WatchProtocolFixtures.accountStamp(), selection: nil, playing: true, observedAt: now)
    }
  }

  @Test func aMalformedNativeSelectionIsRefusedOnDecode() throws {
    let report = try WatchPlayingReport(
      accountStamp: WatchProtocolFixtures.accountStamp(), selection: nil, playing: true, observedAt: now,
      nativeSelection: WatchNativeSelection(feedID: "feed", episodeID: "episode"))
    var object = try #require(JSONSerialization.jsonObject(with: WatchWireCodec.encode(report)) as? [String: Any])
    var native = try #require(object["nativeSelection"] as? [String: Any])
    native["feedID"] = ""
    object["nativeSelection"] = native
    let data = try JSONSerialization.data(withJSONObject: object)
    #expect(throws: WatchProtocolCodingError.invalidSelection) {
      try WatchWireCodec.decode(WatchPlayingReport.self, from: data)
    }
  }
}
