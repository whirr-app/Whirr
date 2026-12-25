import SwiftUI
import Testing

@testable import DesignSystem

/// How the scrubber lays ad breaks out as segments: gaps either side, none at the track's ends,
/// a minimum width, and close breaks drawn as one.
@Suite struct PlaybackScrubberMarksTests {
  typealias Mark = PlaybackScrubber.Mark
  typealias Piece = PlaybackScrubber.TrackPiece

  let width: CGFloat = 345
  let gap = PlayerMetric.scrubberBreakGap

  private func pieces(_ marks: [Mark], width: CGFloat? = nil) -> [Piece] {
    PlaybackScrubber.trackPieces(trackWidth: width ?? self.width, marks: marks)
  }

  /// Gaps are cut only beside a break edge that is not at either end of the track.
  private func expectCoversTrack(_ pieces: [Piece], width: CGFloat? = nil) {
    let width = width ?? self.width
    let drawn = pieces.reduce(0) { $0 + $1.width }
    var gaps: CGFloat = 0
    for (left, right) in zip(pieces, pieces.dropFirst()) {
      #expect(left.isBreak != right.isBreak)
      gaps += right.x - (left.x + left.width)
    }
    #expect(abs(drawn + gaps - width) < 0.0001)
    #expect(pieces.first?.x == 0)
    if let last = pieces.last { #expect(abs(last.x + last.width - width) < 0.0001) }
  }

  @Test func noMarksIsOneProgrammePieceAcrossTheTrack() {
    #expect(pieces([]) == [Piece(x: 0, width: width, isBreak: false)])
  }

  @Test func aMidBarBreakIsSetOffByAGapEachSide() {
    let laid = pieces([Mark(start: 0.4, end: 0.5)])
    #expect(laid.map(\.isBreak) == [false, true, false])
    #expect(abs(laid[0].width - (138 - gap)) < 0.0001)
    #expect(abs(laid[1].x - 138) < 0.0001)
    #expect(abs(laid[1].width - 34.5) < 0.0001)
    #expect(abs(laid[2].x - (172.5 + gap)) < 0.0001)
    expectCoversTrack(laid)
  }

  @Test func breaksAtEitherEndHaveNoGapOnTheirOuterSide() {
    let laid = pieces([Mark(start: 0, end: 0.1), Mark(start: 0.9, end: 1)])
    #expect(laid.map(\.isBreak) == [true, false, true])
    #expect(laid[0].x == 0)
    #expect(abs(laid[2].x + laid[2].width - width) < 0.0001)
    expectCoversTrack(laid)
  }

  @Test func aShortBreakWidensAboutItsCentre() throws {
    // 30 s of a three-hour episode is under a point on the bar.
    let start = 5400.0 / 10800
    let laid = pieces([Mark(start: start, end: start + 30.0 / 10800)])
    let mark = try #require(laid.first { $0.isBreak })
    #expect(abs(mark.width - PlayerMetric.scrubberBreakMinimumWidth) < 0.0001)
    let centre = CGFloat(start + 15.0 / 10800) * width
    #expect(abs(mark.x + mark.width / 2 - centre) < 0.0001)
    expectCoversTrack(laid)
  }

  @Test func aWidenedBreakAtAnEndClampsToItAndCutsNoGapThere() {
    // A 65 s pre-roll in a three-hour episode is about 2pt.
    let laid = pieces([Mark(start: 0, end: 65.0 / 10800)])
    #expect(laid.map(\.isBreak) == [true, false])
    #expect(laid[0].x == 0)
    #expect(abs(laid[0].width - PlayerMetric.scrubberBreakMinimumWidth) < 0.0001)
    #expect(abs(laid[1].x - (PlayerMetric.scrubberBreakMinimumWidth + gap)) < 0.0001)
    expectCoversTrack(laid)

    let tail = pieces([Mark(start: 1 - 1.0 / 345, end: 1)])
    #expect(tail.map(\.isBreak) == [false, true])
    #expect(abs(tail[1].x + tail[1].width - width) < 0.0001)
    expectCoversTrack(tail)
  }

  @Test func breaksCloserThanTheirGapsDrawAsOne() {
    // 3.5pt apart leaves 0.5pt of programme once two 1.5pt gaps are cut.
    let a = Mark(start: 100 / 345, end: 110 / 345)
    let b = Mark(start: 113.5 / 345, end: 120 / 345)
    let laid = pieces([a, b])
    #expect(laid.filter(\.isBreak).count == 1)
    #expect(abs(laid[1].x - 100) < 0.0001)
    #expect(abs(laid[1].width - 20) < 0.0001)
    expectCoversTrack(laid)

    // 4pt apart leaves a visible point of programme.
    let c = Mark(start: 114 / 345, end: 120 / 345)
    #expect(pieces([a, c]).filter(\.isBreak).count == 2)
  }

  @Test func programmeTooThinToSeeAtAnEndJoinsTheBreak() {
    let laid = pieces([Mark(start: 2 / 345, end: 0.2)])
    #expect(laid.map(\.isBreak) == [true, false])
    #expect(laid[0].x == 0)
    expectCoversTrack(laid)
  }

  @Test func invalidMarksAreDroppedAndOutOfRangeOnesClamped() {
    let laid = pieces([
      Mark(start: .nan, end: 0.5), Mark(start: 0.2, end: .infinity), Mark(start: 0.6, end: 0.6),
      Mark(start: 0.8, end: 0.7), Mark(start: -0.5, end: 0.1), Mark(start: 0.95, end: 3),
    ])
    #expect(laid.map(\.isBreak) == [true, false, true])
    #expect(abs(laid[0].width - 34.5) < 0.0001)
    #expect(abs(laid[2].x - 327.75) < 0.0001)
    expectCoversTrack(laid)
  }

  @Test func overlappingMarksMerge() {
    let laid = pieces([Mark(start: 0.3, end: 0.5), Mark(start: 0.4, end: 0.6)])
    let breaks = laid.filter(\.isBreak)
    #expect(breaks.count == 1)
    #expect(abs(breaks[0].x - 103.5) < 0.0001)
    #expect(abs(breaks[0].width - 103.5) < 0.0001)
    expectCoversTrack(laid)
  }

  @Test func aDegenerateTrackLaysNothingOut() {
    #expect(pieces([Mark(start: 0.2, end: 0.4)], width: 0).isEmpty)
    #expect(pieces([], width: .infinity).isEmpty)
  }

  @Test func theAgreedMockLaysOutFourSegments() {
    let duration = 3500.0
    let marks = [(0.0, 65.0), (1120, 1252), (2290, 2425), (3390, 3500)].map {
      Mark(start: $0.0 / duration, end: $0.1 / duration)
    }
    let laid = pieces(marks)
    #expect(laid.map(\.isBreak) == [true, false, true, false, true, false, true])
    expectCoversTrack(laid)
  }

  @Test func theMarkScalesReproduceTheMock() {
    #expect(abs(0.28 * PlayerMetric.scrubberBreakTrackOpacityScale - 0.10) < 0.005)
    #expect(abs(0.82 * PlayerMetric.scrubberBreakFillOpacityScale - 0.34) < 0.005)
  }
}
