import Foundation
import Persistence
import Testing

@testable import AppModel

/// When opening a book offers to read on from the audio.
@Suite struct PickUpOfferPolicyTests {
  private let listened = Date(timeIntervalSince1970: 2_000)

  private func inputs(
    read: Date? = nil, audio: Double? = 0.5, ebook: Double? = 0.3, downloaded: Bool = true,
    listened: Date? = Date(timeIntervalSince1970: 2_000), aligned: Bool = false,
    duration: Double? = nil
  ) -> ReaderPickUpOfferInputs {
    ReaderPickUpOfferInputs(
      lastListenedAt: listened, lastReadAt: read, audioFraction: audio, ebookFraction: ebook,
      isAudioDownloaded: downloaded, durationSeconds: duration, isAligned: aligned)
  }

  /// Aligned places need the audio two minutes ahead.
  @Test func alignedPlacesNeedTheAudioTwoMinutesAhead() {
    #expect(
      PickUpOfferPolicy.shouldOffer(
        inputs(audio: 0.3 + 119.0 / 36_000, ebook: 0.3, aligned: true, duration: 36_000))
        == false)
    #expect(
      PickUpOfferPolicy.shouldOffer(
        inputs(audio: 0.3 + 121.0 / 36_000, ebook: 0.3, aligned: true, duration: 36_000)))
    #expect(PickUpOfferPolicy.shouldOffer(inputs(audio: 0.3, ebook: 0.3, duration: 36_000)))
  }

  @Test func inputsTakeTheAlignedEbookPlaceFromTheChapters() {
    let recency = StoredFormatRecency(
      lastListenedAt: listened, lastReadAt: nil, audioPosition: 18_232,
      durationSeconds: FormatAlignmentTests.duration, ebookProgress: 0.38403755868544598,
      audioChapters: FormatAlignmentTests.chapters, ebookContents: FormatAlignmentTests.contents)
    let made = ReaderPickUpOfferInputs(recency, isAudioDownloaded: true)
    #expect(made.isAligned)
    #expect(abs((made.ebookFraction ?? 0) * FormatAlignmentTests.duration - 18_232) < 10)
    #expect(PickUpOfferPolicy.shouldOffer(made) == false)
    #expect(made.gap == nil)
  }

  @Test func listeningAfterReadingAndFurtherOnIsOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(read: Date(timeIntervalSince1970: 1_000))))
  }

  @Test func listeningWithNoReadingYetIsOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(ebook: nil)))
  }

  @Test func readingLastIsNotOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(read: Date(timeIntervalSince1970: 3_000))) == false)
    #expect(PickUpOfferPolicy.shouldOffer(inputs(read: listened)) == false)
  }

  @Test func neverListenedOnThisPhoneIsNotOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(listened: nil)) == false)
  }

  @Test func audioNotOnThePhoneIsNotOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(downloaded: false)) == false)
  }

  @Test func anUnknownLengthIsNotOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(audio: nil)) == false)
  }

  /// The two fractions only roughly agree, so up to half a percent behind is still
  /// offered.
  @Test func audioUpToTheMarginBehindIsOffered() {
    #expect(PickUpOfferPolicy.shouldOffer(inputs(audio: 0.296, ebook: 0.3)))
    #expect(PickUpOfferPolicy.shouldOffer(inputs(audio: 0.294, ebook: 0.3)) == false)
  }

  @Test func inputsTakeTheAudioFractionFromTheLength() {
    let recency = StoredFormatRecency(
      lastListenedAt: listened, lastReadAt: nil, audioPosition: 9_000, durationSeconds: 36_000,
      ebookProgress: 0.2)
    let made = ReaderPickUpOfferInputs(recency, isAudioDownloaded: true)
    #expect(made.audioFraction == 0.25)
    #expect(made.ebookFraction == 0.2)

    let unknown = StoredFormatRecency(
      lastListenedAt: listened, lastReadAt: nil, audioPosition: 9_000, durationSeconds: nil,
      ebookProgress: nil)
    #expect(ReaderPickUpOfferInputs(unknown, isAudioDownloaded: true).audioFraction == nil)
  }
}
