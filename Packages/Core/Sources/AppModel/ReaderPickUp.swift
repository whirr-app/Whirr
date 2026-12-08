import Foundation
import Persistence
import ReaderCore

/// Where pick-up stands over a `.reading` page: beside
/// `ReaderModel.State`, not a case of it, so no exhaustive switch on the state changes.
public enum ReaderPickUpStatus: Sendable, Equatable {
  /// Finding the place: in the book for Read from here, in the audio for Listen from here.
  case finding(ReaderPickUpDirection)
  /// The audio and the book did not match: the reader stays where it is.
  case notFound
  /// The speech model is not on the device; installing it is offered.
  case needsAsset
  case installingAsset
  /// The device has no recogniser for the language.
  case noRecogniser
  /// The audio could not be loaded or transcribed.
  case failed
  /// The audio was listened to on this phone past the page the book opened at; Go There runs
  /// Read from here.
  case offered
  /// Go There found the audio's place behind the page, so the reader stayed.
  case alreadyPast
}

public enum ReaderPickUpDirection: Sendable, Equatable {
  case readFromHere
  case listenFromHere
}

/// What the player hands the reader for Read from here: the loaded book's files and the playhead
/// it paused at.
public struct ReaderPickUpRequest: Sendable, Equatable {
  public let source: LookBackSource
  public let playhead: Double

  public init(source: LookBackSource, playhead: Double) {
    self.source = source
    self.playhead = playhead
  }
}

/// The book's audio as the reader's pick-up actions need it.
@MainActor
public protocol ReaderPickUpAudio: AnyObject {
  /// Whether the book's audio is on the phone, so Listen from here can probe it.
  func isAudioDownloaded(itemID: String) async -> Bool
  /// The book's files, loading it paused first when it is not the loaded one. Nil when
  /// it could not be loaded with local files.
  func loadedSource(itemID: String) async -> LookBackSource?
  /// Plays the loaded book from `time`.
  func play(itemID: String, from time: Double)
  /// What the pick-up offer decides on, read as the book opens. Nil without a progress row.
  func offerInputs(itemID: String) async -> ReaderPickUpOfferInputs?
  /// Read from here's request for the offer: loads the book paused, replacing what was loaded
  ///, then pauses and takes the playhead. Nil when it cannot be loaded with local files.
  func readFromHereRequest(itemID: String) async -> ReaderPickUpRequest?
  /// The loaded book's playhead, without pausing; nil when `itemID` is not the loaded book.
  func loadedPlayhead(itemID: String) async -> Double?
  /// The speed the book plays at, whether or not it is loaded, for naming a gap.
  func playbackRate(itemID: String) -> Double
}

/// Whether the pick-up offer is switched on.
public protocol PickUpOfferPreference: Sendable {
  var offersPickUp: Bool { get }
}

/// The pick-up offer's setting when nothing reads it: on, its default.
public struct DefaultPickUpOfferPreference: PickUpOfferPreference {
  public init() {}
  public var offersPickUp: Bool { true }
}

/// The reader's route to the recogniser and the book's audio. Nil on `ReaderModel` means neither
/// pick-up action is offered.
public struct ReaderPickUpDependencies {
  public var lookBack: LookBackModel.Dependencies
  public var audio: any ReaderPickUpAudio
  public var offerPreference: any PickUpOfferPreference
  /// Read Along's recogniser and audio; nil means it is not offered.
  public var readAlong: ReadAlongDependencies?

  public init(
    lookBack: LookBackModel.Dependencies, audio: any ReaderPickUpAudio,
    offerPreference: any PickUpOfferPreference = DefaultPickUpOfferPreference(),
    readAlong: ReadAlongDependencies? = nil
  ) {
    self.lookBack = lookBack
    self.audio = audio
    self.offerPreference = offerPreference
    self.readAlong = readAlong
  }
}

/// `ReaderPickUpAudio` over the app's playback and download state.
@MainActor
public final class PlaybackPickUpAudio: ReaderPickUpAudio {
  private let playback: PlaybackModel
  private let downloads: any DownloadReading
  private let library: any LibraryReading

  public init(
    playback: PlaybackModel, downloads: any DownloadReading, library: any LibraryReading
  ) {
    self.playback = playback
    self.downloads = downloads
    self.library = library
  }

  public func isAudioDownloaded(itemID: String) async -> Bool {
    await downloads.currentItemFormatDownloadStatusAsync(itemId: itemID).audio == .completed
  }

  public func loadedSource(itemID: String) async -> LookBackSource? {
    guard await playback.loadPausedForPickUp(itemID: itemID) else { return nil }
    return playback.loadedLookBack
  }

  public func play(itemID: String, from time: Double) {
    guard playback.loadedLookBack?.itemID == itemID else { return }
    playback.play(fromGlobalOffset: time)
  }

  public func offerInputs(itemID: String) async -> ReaderPickUpOfferInputs? {
    guard let recency = library.currentFormatRecency(itemId: itemID) else { return nil }
    return ReaderPickUpOfferInputs(
      recency, isAudioDownloaded: await isAudioDownloaded(itemID: itemID),
      playbackRate: playbackRate(itemID: itemID))
  }

  public func readFromHereRequest(itemID: String) async -> ReaderPickUpRequest? {
    await playback.pickUpRequest(itemID: itemID)
  }

  public func loadedPlayhead(itemID: String) async -> Double? {
    guard playback.loadedLookBack?.itemID == itemID else { return nil }
    return playback.currentTime
  }

  public func playbackRate(itemID: String) -> Double {
    playback.effectiveRate(for: itemID)
  }
}

extension PlaybackModel {
  /// Read from here's request for `itemID`: loads a cold launch's restored book first, as Look
  /// Back does, then pauses and takes the playhead. Nil when the book is not loaded with
  /// local files, as a streamed book is not.
  public func readFromHereRequest(itemID: String) async -> ReaderPickUpRequest? {
    guard await loadForLookBack(itemID: itemID), let source = loadedLookBack,
      source.itemID == itemID
    else { return nil }
    return ReaderPickUpRequest(source: source, playhead: pauseForLookBack())
  }

  /// The pick-up offer's request for `itemID`: any downloaded book, loaded paused if it is not the
  /// loaded one, then paused with its playhead taken.
  public func pickUpRequest(itemID: String) async -> ReaderPickUpRequest? {
    guard await loadPausedForPickUp(itemID: itemID), let source = loadedLookBack,
      source.itemID == itemID
    else { return nil }
    return ReaderPickUpRequest(source: source, playhead: pauseForLookBack())
  }
}
