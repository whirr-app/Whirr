import DesignSystem
import Foundation

/// What the show page may hand to the system share sheet (SECURITY rule 8d). A pure function of
/// the URL and the credential read, so the rule is tested without a view.
nonisolated enum PodcastShareGate {
  /// `url` when it is safe to share, else `nil`.
  ///
  /// - `credentialReadCleared`: the feed's credential read finished and found none. A pending or
  ///   failed read counts as held, so the row is hidden rather than guessed.
  /// - Only credential-free `http(s)` links pass: no userinfo, no query string and no fragment,
  ///   since a token in a URL is not a Keychain credential and nothing detects it.
  static func shareableURL(_ url: URL?, credentialReadCleared: Bool) -> URL? {
    guard credentialReadCleared, let url,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = components.host, host.isEmpty == false,
      components.user == nil, components.password == nil,
      (components.query ?? "").isEmpty, (components.fragment ?? "").isEmpty,
      url.absoluteString.contains("?") == false
    else { return nil }
    return url
  }
}

nonisolated extension PodcastShowViewPresentation {
  static let shareShowLabel = "Share Show"
  static let shareEpisodeLabel = "Share Episode"
  static let shareSystemImage = "square.and.arrow.up"

  /// The episode menu's Share row, or `nil` when there is nothing safe to share. The URL is passed
  /// through `PodcastShareGate` by the caller; the row itself draws a `ShareLink`.
  static func shareEpisodeAction(url: URL?) -> MediaContextAction? {
    url.map {
      MediaContextAction(
        id: PodcastEpisodeViewAction.shareEpisode.rawValue, label: shareEpisodeLabel,
        hint: "Shares a link to this episode's page.", systemImage: shareSystemImage,
        shareURL: $0)
    }
  }
}
