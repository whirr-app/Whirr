import Foundation
import Persistence

/// What the listen offer decides on: this phone's recency, both formats'
/// presence, the speech model, and the Play button's own state.
public struct ListenOfferInputs: Sendable, Equatable {
  public var lastListenedAt: Date?
  public var lastReadAt: Date?
  /// The audio position over the book's length; nil when the length is unknown.
  public var audioFraction: Double?
  public var ebookFraction: Double?
  public var isAudioDownloaded: Bool
  public var isEbookReady: Bool
  public var isSpeechModelInstalled: Bool
  public var isFinished: Bool
  public var isPlaying: Bool
  /// True when `ebookFraction` is on the audio's scale through matching chapters.
  public var isAligned: Bool
  /// The book's length, for the aligned floor.
  public var durationSeconds: Double?

  public init(
    lastListenedAt: Date?, lastReadAt: Date?, audioFraction: Double?, ebookFraction: Double?,
    isAudioDownloaded: Bool, isEbookReady: Bool, isSpeechModelInstalled: Bool,
    isFinished: Bool, isPlaying: Bool, isAligned: Bool = false, durationSeconds: Double? = nil
  ) {
    self.lastListenedAt = lastListenedAt
    self.lastReadAt = lastReadAt
    self.audioFraction = audioFraction
    self.ebookFraction = ebookFraction
    self.isAudioDownloaded = isAudioDownloaded
    self.isEbookReady = isEbookReady
    self.isSpeechModelInstalled = isSpeechModelInstalled
    self.isFinished = isFinished
    self.isPlaying = isPlaying
    self.isAligned = isAligned
    self.durationSeconds = durationSeconds
  }
}

/// Whether item detail's Play asks to start the audio where reading stopped (§4.1). The setting
/// is checked by the caller.
public enum ListenOfferPolicy {
  /// How far the page may be behind the audio and still be offered: the pick-up offer's margin, mirrored.
  public static let behindMargin = PickUpOfferPolicy.behindMargin

  public static func shouldOffer(_ inputs: ListenOfferInputs) -> Bool {
    guard inputs.isFinished == false, inputs.isPlaying == false,
      inputs.isAudioDownloaded, inputs.isEbookReady, inputs.isSpeechModelInstalled,
      let read = inputs.lastReadAt
    else { return false }
    if let listened = inputs.lastListenedAt, listened >= read { return false }
    guard let audio = inputs.audioFraction, let ebook = inputs.ebookFraction else { return false }
    // Aligned places under the gap floor apart are the same place, and Jump would move
    // nothing worth asking about. A raw fraction cannot tell, so it keeps the margin.
    if inputs.isAligned, let duration = inputs.durationSeconds, duration > 0 {
      return (ebook - audio) * duration >= FormatGap.floorSeconds
    }
    return ebook >= audio - behindMargin
  }
}
