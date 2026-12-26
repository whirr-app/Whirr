@testable import PlayerCore

/// One thing to listen to. Every file has the length the server declares and the length it has.
struct SimulatedTitle: Sendable {
  struct File: Sendable {
    let declared: Double
    let real: Double
  }

  let itemID: String
  let episodeID: String?
  let files: [File]
  let chapters: [PlaybackChapter]
  /// Pauses a trim map would cut.
  var pauses: [PlayerTrimMap.Cut] = []
  /// Ads found in it.
  var ads: [PlayerSkipRange] = []

  static let all: [SimulatedTitle] = [
    // Three files, with a chapter that runs across a file boundary and one that ends on one.
    SimulatedTitle(
      itemID: "book-a", episodeID: nil,
      files: [File(declared: 200, real: 200), File(declared: 150, real: 150), File(declared: 250, real: 250)],
      chapters: chapters(at: [0, 90, 200, 420, 600])),
    // An episode whose feed undercounts its length.
    SimulatedTitle(
      itemID: "show", episodeID: "one",
      files: [File(declared: 280, real: 300)], chapters: [],
      pauses: [cut(0, 1.5), cut(20, 21), cut(75.25, 77), cut(140, 146), cut(210, 211.5)],
      ads: [ad(0, 15), ad(60, 90), ad(95, 110), ad(200, 230)]),
    // Another episode of the same show, ending in an ad.
    SimulatedTitle(
      itemID: "show", episodeID: "two",
      files: [File(declared: 240, real: 240)], chapters: [],
      pauses: [cut(33, 34.5), cut(100, 103), cut(180, 181)],
      ads: [ad(100, 130), ad(220, 240, endsItem: true)]),
    SimulatedTitle(
      itemID: "book-b", episodeID: nil,
      files: [File(declared: 360, real: 360)], chapters: chapters(at: [0, 40, 45, 200, 359.6])),
  ]

  var item: PlayerItem { item(isStreaming: false) }

  func item(isStreaming: Bool) -> PlayerItem {
    let tracks = files.enumerated().map { PlaybackTrack(index: $0.offset, duration: $0.element.declared) }
    return PlayerItem(
      id: itemID, episodeID: episodeID, timeline: try! PlaybackTimeline(tracks: tracks),
      chapters: PlaybackChapterMap(chapters: chapters), isStreaming: isStreaming)
  }

  var trimMap: PlayerTrimMap? { pauses.isEmpty ? nil : PlayerTrimMap(cuts: pauses) }

  func start(ofFile index: Int) -> Double { files[..<index].reduce(0) { $0 + $1.declared } }

  /// Where the audio really ends.
  var realEnd: Double { start(ofFile: files.count - 1) + files[files.count - 1].real }

  private static func chapters(at edges: [Double]) -> [PlaybackChapter] {
    zip(edges, edges.dropFirst()).enumerated().map {
      PlaybackChapter(id: "\($0.offset)", title: "Chapter \($0.offset + 1)", start: $0.element.0, end: $0.element.1)
    }
  }

  private static func cut(_ start: Double, _ end: Double) -> PlayerTrimMap.Cut { .init(start: start, end: end) }

  private static func ad(_ start: Double, _ end: Double, endsItem: Bool = false) -> PlayerSkipRange {
    PlayerSkipRange(start: start, end: end, endsItem: endsItem)
  }
}
