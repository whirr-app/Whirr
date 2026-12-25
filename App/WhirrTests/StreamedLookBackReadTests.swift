import AVFoundation
import AdSkip
import Foundation
import Speech
import Synchronization
import Testing

@testable import Whirr

/// Streamed Look Back's read of a window: the stream feed against a loopback
/// server that checks a Bearer, the duration check, the error classes and the renewal policy. The
/// recogniser is not run here; `SpeechEpisodeTranscriberTests` says why.
@Suite("Streamed Look Back read")
nonisolated struct StreamedLookBackReadTests {

  private static let token = "test-token"

  /// Hands out a stale header until asked to renew, then the server's; records each ask.
  nonisolated final class Credentials: StreamCredentialProviding, Sendable {
    let asks = Mutex<[Bool]>([])
    let stale: Bool
    let staleAfterRenewal: Bool

    init(stale: Bool, staleAfterRenewal: Bool = false) {
      self.stale = stale
      self.staleAfterRenewal = staleAfterRenewal
    }

    func lookBackHeaders(for url: URL, renewing: Bool) async throws -> [String: String] {
      asks.withLock { $0.append(renewing) }
      let isStale = renewing ? staleAfterRenewal : stale
      return ["Authorization": "Bearer \(isStale ? "expired" : StreamedLookBackReadTests.token)"]
    }
  }

  private func fixture(_ name: String, _ fileExtension: String) throws -> URL {
    let bundle = Bundle(for: BundleToken.self)
    if let url = bundle.url(forResource: name, withExtension: fileExtension, subdirectory: "Fixtures") {
      return url
    }
    return try #require(bundle.url(forResource: name, withExtension: fileExtension))
  }

  private func serve(_ file: URL) async throws -> (LoopbackRangeServer, URL) {
    let server = try LoopbackRangeServer(body: try Data(contentsOf: file), token: Self.token)
    return (server, try await server.start())
  }

  private func target() throws -> AVAudioFormat {
    try #require(
      AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false))
  }

  /// Every sample the feed yields, with the first buffer's stamp.
  private func samples(_ feed: inout SpeechAudioFeed) throws -> (start: CMTime?, samples: [Int16]) {
    var start: CMTime?
    var samples: [Int16] = []
    while let inputs = try feed.next() {
      for input in inputs {
        if start == nil { start = input.bufferStartTime }
        let buffer = input.buffer
        let channel = try #require(buffer.int16ChannelData)
        samples += UnsafeBufferPointer(start: channel[0], count: Int(buffer.frameLength))
      }
    }
    return (start, samples)
  }

  /// The length a server reports: the file's precise one.
  private func preciseDuration(of file: URL) async throws -> Double {
    let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    return try await asset.load(.duration).seconds
  }

  // MARK: - Reading

  @Test(
    "a streamed window decodes to the file's samples",
    arguments: [("streamed-look-back", "m4b", "audio/mp4"), ("trim-silences-cbr", "mp3", "audio/mpeg")])
  func streamMatchesFile(name: String, fileExtension: String, mimeType: String) async throws {
    let file = try fixture(name, fileExtension)
    let (server, url) = try await serve(file)
    defer { server.stop() }
    let slice = TimeSpan(start: 2, end: 7)

    let stream = try await SpeechAudioFeed.openStream(
      url: url, headers: ["Authorization": "Bearer \(Self.token)"], mimeType: mimeType)
    var streamed = try SpeechAudioFeed.open(stream, target: try target(), slice: slice)
    var local = try await SpeechAudioFeed.open(url: file, target: try target(), slice: slice)
    let localStream = try await SpeechAudioFeed.openStream(url: file, headers: [:], mimeType: mimeType)
    var composed = try SpeechAudioFeed.open(localStream, target: try target(), slice: slice)
    let fromStream = try samples(&streamed)
    let fromFile = try samples(&local)
    let fromComposition = try samples(&composed)

    // The network adds nothing. For AAC the stream reads what a composition of the file reads;
    // the resampler's last frame rounds with how the decoded buffers arrived, so they may end a
    // sample or two apart, and every sample they share is identical. For MP3 AVFoundation trims the
    // decoder delay on some loads and not others, so any two reads may sit one delay (12 ms) apart.
    #expect(fromStream.start == fromComposition.start)
    #expect(fromStream.start == fromFile.start)
    #expect(fromStream.samples.isEmpty == false)
    #expect(server.counts.authorized > 0)
    let allowed = Self.converterSlack + (fileExtension == "mp3" ? Int(try target().sampleRate * 0.026) : 0)
    #expect(abs(fromStream.samples.count - fromComposition.samples.count) <= allowed)
    #expect(abs(fromStream.samples.count - fromFile.samples.count) <= allowed)
    if fileExtension != "mp3" {
      let shared = min(fromStream.samples.count, fromComposition.samples.count)
      #expect(fromStream.samples.prefix(shared) == fromComposition.samples.prefix(shared))
    } else {
      // Same audio, not only the same length: at its best lag within one frame, the stream
      // correlates with the file route almost perfectly.
      let lag = Int(try target().sampleRate * 0.026)
      #expect(Self.bestCorrelation(fromStream.samples, fromFile.samples, maxLag: lag) > 0.98)
    }
  }

  /// The highest normalised correlation of half a second of `a`, from its middle, against `b`
  /// shifted by up to `maxLag` samples. Half a second keeps a debug build quick.
  private static func bestCorrelation(_ a: [Int16], _ b: [Int16], maxLag: Int) -> Double {
    let x = a.map(Double.init)
    let y = b.map(Double.init)
    let length = 8_000
    let from = max(maxLag, (x.count - length) / 2)
    let range = from..<min(from + length, x.count, y.count - maxLag)
    var best = -1.0
    for lag in -maxLag...maxLag {
      var dot = 0.0
      var xx = 0.0
      var yy = 0.0
      for i in range {
        dot += x[i] * y[i + lag]
        xx += x[i] * x[i]
        yy += y[i + lag] * y[i + lag]
      }
      if xx > 0, yy > 0 { best = max(best, dot / (xx * yy).squareRoot()) }
    }
    return best
  }

  private static let converterSlack = 2

  @Test("a streamed MP3 with no Xing header is refused for its clock")
  func noXingMP3IsRefused() async throws {
    let file = try fixture("streamed-look-back-vbr-noxing", "mp3")
    let (server, url) = try await serve(file)
    defer { server.stop() }

    let stream = try await SpeechAudioFeed.openStream(
      url: url, headers: ["Authorization": "Bearer \(Self.token)"], mimeType: "audio/mpeg")
    let declared = try await preciseDuration(of: file)

    #expect(throws: TranscriptionStreamRefused.self) {
      try SpeechEpisodeTranscriber.checkClock(of: stream.duration, declared: declared, mimeType: "audio/mpeg")
    }
  }

  @Test("the clock check passes a matching MP3 and ignores other formats")
  func clockCheck() throws {
    try SpeechEpisodeTranscriber.checkClock(of: 100.5, declared: 100, mimeType: "audio/mpeg")
    try SpeechEpisodeTranscriber.checkClock(of: 50, declared: 100, mimeType: "audio/mp4")
    #expect(throws: TranscriptionStreamRefused.self) {
      try SpeechEpisodeTranscriber.checkClock(of: 97.9, declared: 100, mimeType: "audio/mpeg; charset=x")
    }
  }

  // MARK: - Failures

  @Test(
    "a stream read without the Bearer is an authentication failure",
    arguments: [("streamed-look-back", "m4b", "audio/mp4"), ("trim-silences-cbr", "mp3", "audio/mpeg")])
  func missingBearerIsAuthentication(name: String, fileExtension: String, mimeType: String) async throws {
    let (server, url) = try await serve(try fixture(name, fileExtension))
    defer { server.stop() }

    let error = await #expect(throws: (any Error).self) {
      _ = try await SpeechAudioFeed.openStream(
        url: url, headers: ["Authorization": "Bearer expired"], mimeType: mimeType)
    }
    #expect(error.map(StreamReadFailure.init) == .authentication)
  }

  @Test("a refused connection is offline")
  func refusedConnectionIsOffline() async throws {
    // Port 1 on loopback has no listener, so the connection is refused at once.
    let url = try #require(URL(string: "http://127.0.0.1:1/api/items/li_1/file/7"))

    let error = await #expect(throws: (any Error).self) {
      _ = try await SpeechAudioFeed.openStream(
        url: url, headers: ["Authorization": "Bearer \(Self.token)"], mimeType: "audio/mp4")
    }
    let unwrapped = try #require(error)
    #expect(StreamReadFailure(unwrapped) == .offline)
    #expect(StreamReadFailure.surfaced(unwrapped) as? TranscriptionAudioUnreachable == .init(.offline))
  }

  /// Low Data Mode cannot be switched on for loopback, so the error AVFoundation would wrap is
  /// built by hand.
  @Test("a constrained-network refusal is Low Data Mode")
  func constrainedIsLowDataMode() {
    let underlying = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
      userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue])
    let error = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: underlying])

    #expect(StreamReadFailure(error) == .lowDataMode)
    #expect(StreamReadFailure.surfaced(error) as? TranscriptionAudioUnreachable == .init(.lowDataMode))
  }

  @Test("an empty stream and an authentication error both ask for renewal; other errors do not")
  func classification() {
    let auth = NSError(
      domain: AVFoundationErrorDomain, code: -11800,
      userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired)])
    #expect(StreamReadFailure(auth) == .authentication)
    #expect(StreamReadFailure(SpeechAudioFeed.StreamFailure.noAudioTrack) == .authentication)
    #expect(StreamReadFailure(CancellationError()) == .other)
    #expect(StreamReadFailure(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)) == .other)
    #expect(StreamReadFailure(SpeechAudioFeed.Failure.unreadable) == .other)
  }

  // MARK: - Renewal

  private func open(_ url: URL, mimeType: String) -> (_ headers: [String: String]) async throws -> Double {
    { headers in
      try await SpeechAudioFeed.openStream(url: url, headers: headers, mimeType: mimeType).duration
    }
  }

  @Test("a stale header is renewed once and the read succeeds", arguments: ["audio/mp4", "audio/mpeg"])
  func renewsOnce(mimeType: String) async throws {
    let file =
      mimeType == "audio/mp4"
      ? try fixture("streamed-look-back", "m4b") : try fixture("trim-silences-cbr", "mp3")
    let (server, url) = try await serve(file)
    defer { server.stop() }
    let credentials = Credentials(stale: true)

    let duration = try await SpeechEpisodeTranscriber.withStreamRenewal(
      url: url, credentials: credentials, read: open(url, mimeType: mimeType))

    #expect(duration > 0)
    #expect(credentials.asks.withLock { $0 } == [false, true])
  }

  @Test("a fresh header is not renewed")
  func freshHeaderIsNotRenewed() async throws {
    let (server, url) = try await serve(try fixture("streamed-look-back", "m4b"))
    defer { server.stop() }
    let credentials = Credentials(stale: false)

    _ = try await SpeechEpisodeTranscriber.withStreamRenewal(
      url: url, credentials: credentials, read: open(url, mimeType: "audio/mp4"))

    #expect(credentials.asks.withLock { $0 } == [false])
  }

  @Test("a second authentication failure is signed out")
  func secondFailureIsSignedOut() async throws {
    let (server, url) = try await serve(try fixture("streamed-look-back", "m4b"))
    defer { server.stop() }
    let credentials = Credentials(stale: true, staleAfterRenewal: true)

    await #expect(throws: TranscriptionAudioUnreachable(.signedOut)) {
      _ = try await SpeechEpisodeTranscriber.withStreamRenewal(
        url: url, credentials: credentials, read: open(url, mimeType: "audio/mp4"))
    }
    #expect(credentials.asks.withLock { $0 } == [false, true])
  }

  @Test("a stream still empty after renewal is unreadable, not signed out")
  func stillEmptyIsUnreadable() async throws {
    let credentials = Credentials(stale: false)

    await #expect(throws: SpeechAudioFeed.Failure.unreadable) {
      _ = try await SpeechEpisodeTranscriber.withStreamRenewal(
        url: URL(string: "https://abs.example/api/items/li/file/1")!, credentials: credentials
      ) { _ -> Double in throw SpeechAudioFeed.StreamFailure.noAudioTrack }
    }
    #expect(credentials.asks.withLock { $0 } == [false, true])
  }

  @Test("a transcriber with no credentials refuses a stream")
  func noCredentialsRefuses() async {
    await #expect(throws: TranscriptionAudioUnreachable(.signedOut)) {
      _ = try await SpeechEpisodeTranscriber().transcript(
        of: .stream(URL(string: "https://abs.example/api/items/li/file/1")!, mimeType: nil, duration: 10),
        windows: [TimeSpan(start: 0, end: 5)])
    }
  }
}

private final class BundleToken {}
