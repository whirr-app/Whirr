import Foundation

/// Stamps the header for a Look Back read of a session stream resource. The App's playback
/// decorator conforms, so a header is built where the player's are and never reaches AppModel or
/// Core.
nonisolated protocol StreamCredentialProviding: Sendable {
  /// The request headers for `url`, stamped on the account, whether or not a session is open.
  /// `renewing` forces one token refresh first. Throws `TranscriptionAudioUnreachable(.signedOut)`
  /// when no credential exists or the account must sign in again, and `.offline` when a renewal
  /// cannot reach the server.
  func lookBackHeaders(for url: URL, renewing: Bool) async throws -> [String: String]
}
