import Foundation
import Persistence

/// What the pick-up offer decides on: when this phone last listened and
/// read, how far through each format is, and whether the audio is on the phone.
public struct ReaderPickUpOfferInputs: Sendable, Equatable {
  public var lastListenedAt: Date?
  public var lastReadAt: Date?
  /// The audio position over the book's length; nil when the length is unknown.
  public var audioFraction: Double?
  public var ebookFraction: Double?
  public var isAudioDownloaded: Bool
  /// The book's length, for naming the gap.
  public var durationSeconds: Double?
  /// True when `ebookFraction` is on the audio's scale through matching chapters.
  public var isAligned: Bool
  /// The speed the book plays at, so the gap is named in the listener's own time.
  public var playbackRate: Double

  public init(
    lastListenedAt: Date?, lastReadAt: Date?, audioFraction: Double?, ebookFraction: Double?,
    isAudioDownloaded: Bool, durationSeconds: Double? = nil, isAligned: Bool = false,
    playbackRate: Double = 1
  ) {
    self.lastListenedAt = lastListenedAt
    self.lastReadAt = lastReadAt
    self.audioFraction = audioFraction
    self.ebookFraction = ebookFraction
    self.isAudioDownloaded = isAudioDownloaded
    self.durationSeconds = durationSeconds
    self.isAligned = isAligned
    self.playbackRate = playbackRate
  }

  public init(
    _ recency: StoredFormatRecency, isAudioDownloaded: Bool, playbackRate: Double = 1
  ) {
    let duration = recency.durationSeconds ?? 0
    let aligned = recency.alignedEbookPlace
    self.init(
      lastListenedAt: recency.lastListenedAt, lastReadAt: recency.lastReadAt,
      audioFraction: duration > 0 ? recency.audioPosition / duration : nil,
      ebookFraction: aligned?.fraction ?? recency.ebookProgress,
      isAudioDownloaded: isAudioDownloaded, durationSeconds: recency.durationSeconds,
      isAligned: aligned?.isAligned ?? false, playbackRate: playbackRate)
  }

  /// How far the audio is past the page, in listening time at the book's speed; nil when too small
  /// to name. An ebook never opened counts from its start, as the policy does.
  public var gap: Double? {
    FormatGap.seconds(
      ahead: audioFraction, behind: ebookFraction ?? 0, duration: durationSeconds,
      rate: playbackRate)
  }
}

/// Whether opening a book offers to read on from where the audio stopped (§4.2).
public enum PickUpOfferPolicy {
  /// How far the audio may be behind the page and still be offered: the two fractions
  /// only roughly agree, and Go There's own guard catches a landing behind the page. Half a
  /// percent, about 4 minutes of a 13-hour book.
  public static let behindMargin = 0.005

  public static func shouldOffer(_ inputs: ReaderPickUpOfferInputs) -> Bool {
    guard inputs.isAudioDownloaded, let listened = inputs.lastListenedAt else { return false }
    if let read = inputs.lastReadAt, read >= listened { return false }
    guard let audio = inputs.audioFraction else { return false }
    // As for the listen offer, aligned places under the gap floor apart are one place.
    if inputs.isAligned, let ebook = inputs.ebookFraction, let duration = inputs.durationSeconds,
      duration > 0
    {
      return (audio - ebook) * duration >= FormatGap.floorSeconds
    }
    return audio >= (inputs.ebookFraction ?? 0) - behindMargin
  }
}
