/// An optional device-ownership gate installed by the application composition root. A returned
/// position belongs to the requested selection only; an unavailable prior owner leaves playback
/// stopped with actionable copy rather than opening another server session.
public enum PlaybackStartAuthorization: Sendable, Equatable {
  /// `positionIfDownloaded` is a peer's place that may be older than the server's. It is used only
  /// when the start turns out to play a complete download, which never asks the server.
  case allowed(position: Double?, positionIfDownloaded: Double? = nil)
  case denied(message: String)
}
