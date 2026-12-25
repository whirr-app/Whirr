import SwiftUI

extension PlaybackScrubber {
  /// A stretch of the bar drawn as a separate, dimmer segment, as fractions of the bar. The caller
  /// says what it means, through the accessibility value it already supplies.
  public struct Mark: Sendable, Equatable {
    /// `0...1`.
    public let start: Double
    /// `0...1`, after `start`.
    public let end: Double

    public init(start: Double, end: Double) {
      self.start = start
      self.end = end
    }
  }

  /// One drawn piece of a marked track, in points from the track's leading edge. The space between
  /// pieces is the gap that sets a break off from the programme around it.
  public struct TrackPiece: Sendable, Equatable {
    public let x: CGFloat
    public let width: CGFloat
    public let isBreak: Bool

    public init(x: CGFloat, width: CGFloat, isBreak: Bool) {
      self.x = x
      self.width = width
      self.isBreak = isBreak
    }
  }

  /// A programme piece narrower than this after its gaps is not drawn; the breaks either side of it
  /// draw as one, so two breaks closer than a few points read as a single segment.
  nonisolated static let slenderestProgrammePiece: CGFloat = 1

  /// Lays `marks` out across a track `trackWidth` wide: break pieces at least
  /// `scrubberBreakMinimumWidth` wide, each set off by `scrubberBreakGap` cut from the programme
  /// beside it. No gap is cut at either end of the track, where nothing lies beyond the break.
  nonisolated public static func trackPieces(trackWidth: CGFloat, marks: [Mark]) -> [TrackPiece] {
    guard trackWidth > 0, trackWidth.isFinite else { return [] }
    let gap = PlayerMetric.scrubberBreakGap
    var breaks = widenedBreaks(cleanedBreaks(marks, trackWidth: trackWidth), trackWidth: trackWidth)

    // A programme piece too thin to see once its gaps are cut joins the breaks around it.
    var joined: [ClosedRange<CGFloat>] = []
    for span in breaks {
      if let last = joined.last,
        span.lowerBound - last.upperBound - 2 * gap < slenderestProgrammePiece
      {
        joined[joined.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
      } else {
        joined.append(span)
      }
    }
    breaks = joined
    if let first = breaks.first, first.lowerBound > 0,
      first.lowerBound - gap < slenderestProgrammePiece
    {
      breaks[0] = 0...first.upperBound
    }
    if let last = breaks.last, last.upperBound < trackWidth,
      trackWidth - last.upperBound - gap < slenderestProgrammePiece
    {
      breaks[breaks.count - 1] = last.lowerBound...trackWidth
    }

    var pieces: [TrackPiece] = []
    var cursor: CGFloat = 0
    for span in breaks {
      if span.lowerBound > 0 {
        pieces.append(TrackPiece(x: cursor, width: span.lowerBound - gap - cursor, isBreak: false))
      }
      pieces.append(
        TrackPiece(x: span.lowerBound, width: span.upperBound - span.lowerBound, isBreak: true))
      cursor = span.upperBound < trackWidth ? span.upperBound + gap : trackWidth
    }
    if cursor < trackWidth {
      pieces.append(TrackPiece(x: cursor, width: trackWidth - cursor, isBreak: false))
    }
    return pieces
  }

  /// Finite, non-empty marks clamped to the track, in points, sorted and with overlaps merged.
  nonisolated private static func cleanedBreaks(_ marks: [Mark], trackWidth: CGFloat) -> [ClosedRange<CGFloat>] {
    let spans = marks.compactMap { mark -> ClosedRange<CGFloat>? in
      guard mark.start.isFinite, mark.end.isFinite else { return nil }
      let start = min(max(mark.start, 0), 1)
      let end = min(max(mark.end, 0), 1)
      guard start < end else { return nil }
      return (CGFloat(start) * trackWidth)...(CGFloat(end) * trackWidth)
    }
    return merged(spans.sorted { $0.lowerBound < $1.lowerBound })
  }

  /// Each break at least the minimum width, grown about its centre and kept on the track.
  nonisolated private static func widenedBreaks(
    _ spans: [ClosedRange<CGFloat>], trackWidth: CGFloat
  ) -> [ClosedRange<CGFloat>] {
    let minimum = min(PlayerMetric.scrubberBreakMinimumWidth, trackWidth)
    return merged(
      spans.map { span in
        guard span.upperBound - span.lowerBound < minimum else { return span }
        let centre = (span.lowerBound + span.upperBound) / 2
        let start = min(max(centre - minimum / 2, 0), trackWidth - minimum)
        return start...(start + minimum)
      })
  }

  /// Sorted spans with every touching or overlapping pair made one.
  nonisolated private static func merged(_ spans: [ClosedRange<CGFloat>]) -> [ClosedRange<CGFloat>] {
    var result: [ClosedRange<CGFloat>] = []
    for span in spans {
      if let last = result.last, span.lowerBound <= last.upperBound {
        result[result.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
      } else {
        result.append(span)
      }
    }
    return result
  }
}
