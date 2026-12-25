import AdSkip
import Foundation
import PlayerCore

/// What stopped a read of a session stream, decided from what AVFoundation threw. Streams only: a
/// file read maps nothing.
nonisolated enum StreamReadFailure: Equatable {
  /// The server refused the credential, or the stream loaded empty, which an MP3 refused for want
  /// of a credential can do. Worth one renewal.
  case authentication
  /// Low Data Mode refused the read.
  case lowDataMode
  /// Any other URL-loading failure: no route, a dropped or stalled connection.
  case offline
  /// Not a network failure: the audio itself, the recogniser, or cancellation.
  case other

  init(_ error: any Error) {
    if error is CancellationError {
      self = .other
    } else if error as? SpeechAudioFeed.StreamFailure == .noAudioTrack {
      self = .authentication
    } else if AudioEngineFailure(assetLoadError: error, responseStatusCode: 0).isAuthenticationFailure {
      self = .authentication
    } else {
      let chain = Self.chain(error)
      if chain.contains(where: Self.isConstrained) {
        self = .lowDataMode
      } else if chain.contains(where: { $0.domain == NSURLErrorDomain && $0.code != NSURLErrorCancelled }) {
        self = .offline
      } else {
        self = .other
      }
    }
  }

  /// The error the caller sees for a failure that renewal cannot help: Look Back's failure for a
  /// network problem, or the error as it was.
  static func surfaced(_ error: any Error) -> any Error {
    switch StreamReadFailure(error) {
    case .lowDataMode: TranscriptionAudioUnreachable(.lowDataMode)
    case .offline: TranscriptionAudioUnreachable(.offline)
    case .authentication, .other: error
    }
  }

  /// The error and its `NSUnderlyingErrorKey` chain, bounded: AVFoundation wraps the URL-loading
  /// error a level or two down.
  private static func chain(_ error: any Error) -> [NSError] {
    var chain: [NSError] = []
    var current: NSError? = error as NSError
    while let error = current, chain.count < 6 {
      chain.append(error)
      current = error.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return chain
  }

  private static func isConstrained(_ error: NSError) -> Bool {
    guard let reason = error.userInfo[NSURLErrorNetworkUnavailableReasonKey] as? Int else { return false }
    return reason == URLError.NetworkUnavailableReason.constrained.rawValue
  }
}
