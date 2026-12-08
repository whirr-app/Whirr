import Foundation

extension SetupFlowCopy {
  /// Appended when an `https://` check of a local-network address fails before the server could
  /// answer. Most home Audiobookshelf servers have no TLS, and setup defaults to `https://`
  /// (SECURITY.md rule 1), so the likeliest fix is the scheme. The app never retries over HTTP by
  /// itself: switching is the user's deliberate choice.
  public static let localHTTPSHint =
    "Servers on a home network often don't use HTTPS. If yours doesn't, switch the protocol to http:// and try again."

  /// The failure copy for a server check, with `localHTTPSHint` as its own paragraph where it
  /// applies.
  public static func serverValidationFailureText(for url: URL, message: RecoveryMessage) -> String {
    guard let hint = localHTTPSHint(for: url, failure: message.key) else { return message.text }
    return "\(message.text)\n\(hint)"
  }

  /// The hint for an `https://` failure at a local or private address, or nil.
  ///
  /// Only failures where nothing usable answered qualify: an unreachable server or an unclassified
  /// error. A certificate failure, a redirect, a proxy refusal or a wrong server all prove the
  /// server answered (over TLS, for a certificate), so the scheme is not the problem, and
  /// suggesting http:// to a self-signed server would only nudge it towards cleartext.
  public static func localHTTPSHint(for url: URL, failure: RecoveryMessage.Key) -> String? {
    guard url.scheme?.lowercased() == "https" else { return nil }
    switch failure {
    case .unreachable, .generic: break
    default: return nil
    }
    guard let host = url.host(percentEncoded: false), isLocalNetworkHost(host) else { return nil }
    return localHTTPSHint
  }

  /// Private, loopback, link-local and Tailscale CGNAT addresses, `.local` mDNS names,
  /// `localhost`, and single-label names, which only resolve through a local DNS search domain.
  /// A tailnet MagicDNS name (`*.ts.net`) is excluded: Tailscale can issue it a real certificate.
  static func isLocalNetworkHost(_ rawHost: String) -> Bool {
    var host = rawHost.lowercased()
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    if host.hasSuffix(".") { host.removeLast() }
    if host.contains(":") { return isLocalIPv6(host) }
    if let octets = ipv4Octets(host) { return isLocalIPv4(octets) }
    if host == "localhost" || host.hasSuffix(".local") { return true }
    return host.isEmpty == false && host.contains(".") == false
  }

  private static func ipv4Octets(_ host: String) -> [Int]? {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    let octets = parts.compactMap { Int($0) }.filter { (0...255).contains($0) }
    return octets.count == 4 ? octets : nil
  }

  private static func isLocalIPv4(_ octets: [Int]) -> Bool {
    switch (octets[0], octets[1]) {
    case (10, _), (127, _), (192, 168), (169, 254): return true
    case (172, 16...31): return true
    case (100, 64...127): return true  // CGNAT, where Tailscale assigns node addresses.
    default: return false
    }
  }

  private static func isLocalIPv6(_ host: String) -> Bool {
    host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
  }
}
