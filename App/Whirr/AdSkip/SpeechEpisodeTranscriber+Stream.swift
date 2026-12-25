import AdSkip
import Foundation

/// Look Back on a book that streams: each window is read from the session stream resource through
/// a composition, with a header stamped at the read.
extension SpeechEpisodeTranscriber {
  /// How far a streamed MP3's own length may stray from the server's before its clock is not
  /// trusted. An MP3 with no Xing header is read on an estimate that the iPhone put
  /// 11–14% out; one with a header matched to within 0.001%.
  static let streamDurationTolerance = 0.02

  func transcript(of audio: TranscriptionAudio, windows: [TimeSpan]) async throws -> Transcript {
    switch audio {
    case .file(let url):
      return try await transcript(ofFileAt: url, windows: windows)
    case .stream(let url, let mimeType, let declaredDuration):
      guard let streamCredentials else { throw TranscriptionAudioUnreachable(.signedOut) }
      let ready = try await AdSkipSpeech.readiness()
      return try await Self.withStreamRenewal(url: url, credentials: streamCredentials) { headers in
        let stream = try await SpeechAudioFeed.openStream(url: url, headers: headers, mimeType: mimeType)
        try Self.checkClock(of: stream.duration, declared: declaredDuration, mimeType: mimeType)
        var words: [TranscriptWord] = []
        for window in windows {
          try Task.checkCancellation()
          let slice = TranscriptionWindows.slice(for: window, duration: stream.duration)
          var feed = try SpeechAudioFeed.open(stream, target: ready.target, slice: slice)
          let runs = try await Self.timedRuns(of: &feed, ready: ready)
          words += TranscriptionWindows.words(WordSplitter.words(from: runs), keptBy: window)
        }
        return Transcript(
          words: words.sorted { ($0.start, $0.end) < ($1.start, $1.end) }, duration: stream.duration)
      }
    }
  }

  /// `read` runs with a header stamped from the cached token. On an authentication
  /// failure it runs once more with a renewed one, and a second authentication failure is
  /// `.signedOut`. Network failures become Look Back's own errors; anything else is thrown as it
  /// was. A renewal reconfigures nothing: the player's own single renewal stays separate.
  static func withStreamRenewal<T>(
    url: URL, credentials: any StreamCredentialProviding,
    read: (_ headers: [String: String]) async throws -> T
  ) async throws -> T {
    do {
      return try await read(credentials.lookBackHeaders(for: url, renewing: false))
    } catch {
      guard StreamReadFailure(error) == .authentication else { throw StreamReadFailure.surfaced(error) }
    }
    try Task.checkCancellation()
    do {
      return try await read(credentials.lookBackHeaders(for: url, renewing: true))
    } catch {
      guard StreamReadFailure(error) == .authentication else { throw StreamReadFailure.surfaced(error) }
      // Still empty with a fresh credential: the stream has no audio, which no token fixes.
      if error as? SpeechAudioFeed.StreamFailure == .noAudioTrack { throw SpeechAudioFeed.Failure.unreadable }
      throw TranscriptionAudioUnreachable(.signedOut)
    }
  }

  /// Refuses a streamed MP3 whose length strays from the server's by more than the tolerance: its
  /// words would land at the wrong times. Other formats carry their own index.
  static func checkClock(of duration: Double, declared: Double, mimeType: String?) throws {
    guard isMP3(mimeType), declared > 0 else { return }
    if abs(duration - declared) / declared > streamDurationTolerance { throw TranscriptionStreamRefused() }
  }

  private static func isMP3(_ mimeType: String?) -> Bool {
    guard
      let base = mimeType?.split(separator: ";").first.map({
        $0.trimmingCharacters(in: .whitespaces).lowercased()
      })
    else { return false }
    return ["audio/mpeg", "audio/mp3", "audio/mpeg3", "audio/x-mpeg", "audio/x-mp3"].contains(base)
  }
}
