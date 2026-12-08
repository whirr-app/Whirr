import Foundation

/// The one alternative address setup offers after a failed check of a local server: the same
/// host over `http`, or the same host on Audiobookshelf's Docker port. Offered, never tried: the
/// user's tap makes the request, so the app never switches to cleartext by itself (SECURITY.md
/// rule 1).
public struct ServerAddressSuggestion: Sendable, Equatable {
  /// The port the Audiobookshelf compose file publishes, which most home servers use.
  public static let dockerPort = 13378

  public let address: ServerAddressInput

  public var title: String { "Try \(address.scheme.rawValue)://\(address.displayAddress)" }

  /// Nil unless `url` is a local host (`SetupFlowCopy.isLocalNetworkHost`, which includes
  /// single-label names and Tailscale's 100.64/10) and the failure fits one rule:
  /// - over `https`, nothing answered, or something answered but not over TLS: the same address
  ///   over `http`;
  /// - otherwise, nothing answered at an address with no port: the same address on port 13378.
  public init?(failedURL url: URL, failure: RecoveryMessage.Key) {
    guard let host = url.host(percentEncoded: false), SetupFlowCopy.isLocalNetworkHost(host),
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let isHTTPS = url.scheme?.lowercased() == "https"
    let nothingAnswered = failure == .unreachable || failure == .generic

    if isHTTPS, nothingAnswered || failure == .httpsNotSupported {
      components.scheme = ServerAddressScheme.http.rawValue
    } else if nothingAnswered, components.port == nil {
      components.port = Self.dockerPort
    } else {
      return nil
    }
    guard let candidate = components.string,
      let address = ServerAddressInput(text: candidate, defaultScheme: .http)
    else { return nil }
    self.address = address
  }
}

extension SetupFlowModel.State {
  /// The single inline suggestion for a failed server check, or nil.
  public var serverSuggestion: ServerAddressSuggestion? {
    guard case .serverValidationFailed(let url?, _, let message) = self else { return nil }
    return ServerAddressSuggestion(failedURL: url, failure: message.key)
  }
}
