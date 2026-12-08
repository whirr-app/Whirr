import AppModel
import Foundation
import Testing

/// A home server on a LAN address rarely has TLS, and setup defaults to `https://`, so a first
/// attempt at such an address usually fails before the user has thought about the scheme. The
/// hint points at the scheme control instead of silently retrying over HTTP (SECURITY.md rule 1).
@Suite("Local HTTPS failure hint")
struct SetupLocalHTTPSHintTests {

  @Test(
    "an HTTPS failure on a local or private address suggests http",
    arguments: [
      "https://192.168.1.10:13378", "https://10.0.0.4", "https://172.20.3.9:8080",
      "https://127.0.0.1:13378", "https://169.254.10.2", "https://100.101.102.103",
      "https://bookshelf.local:13378", "https://localhost:13378", "https://[fd12:3456::1]:13378",
      "https://[fe80::1]", "https://nas", "https://BOOKSHELF.LOCAL",
    ])
  func localHTTPSFailureSuggestsHTTP(address: String) throws {
    let url = try #require(URL(string: address))
    let hint = try #require(SetupFlowCopy.localHTTPSHint(for: url, failure: .unreachable))
    #expect(hint.contains("http://"))
  }

  @Test(
    "a public or tailnet hostname gets no hint",
    arguments: [
      "https://books.example.com", "https://8.8.8.8", "https://172.32.0.1", "https://100.128.0.1",
      "https://my-nas.tail1234.ts.net", "https://[2001:db8::1]",
    ])
  func publicHostGetsNoHint(address: String) throws {
    let url = try #require(URL(string: address))
    #expect(SetupFlowCopy.localHTTPSHint(for: url, failure: .unreachable) == nil)
  }

  @Test("an address already on http gets no hint")
  func plainHTTPGetsNoHint() throws {
    let url = try #require(URL(string: "http://192.168.1.10:13378"))
    #expect(SetupFlowCopy.localHTTPSHint(for: url, failure: .unreachable) == nil)
  }

  @Test(
    "only connection-level failures carry the hint",
    arguments: [RecoveryMessage.Key.unreachable, .generic])
  func connectionFailuresCarryTheHint(key: RecoveryMessage.Key) throws {
    let url = try #require(URL(string: "https://192.168.1.10"))
    #expect(SetupFlowCopy.localHTTPSHint(for: url, failure: key) != nil)
  }

  @Test(
    "a failure that proves the server answered gets no hint",
    arguments: [
      RecoveryMessage.Key.malformedURL, .tlsUntrusted, .incompatibleServer,
      .notAudiobookshelfServer, .blockedByProxy, .redirected, .redirectedToSignIn, .notFoundAtPath,
      .upstreamUnavailable, .serverNotSetUp, .httpsNotSupported,
    ])
  func answeredFailuresGetNoHint(key: RecoveryMessage.Key) throws {
    let url = try #require(URL(string: "https://192.168.1.10"))
    #expect(SetupFlowCopy.localHTTPSHint(for: url, failure: key) == nil)
  }

  @Test("the hint is a separate paragraph appended to the failure copy")
  func messageAppendsTheHint() throws {
    let url = try #require(URL(string: "https://192.168.1.10"))
    let failure = SetupFlowCopy.recoveryMessage(for: .unreachable)
    let hint = try #require(SetupFlowCopy.localHTTPSHint(for: url, failure: failure.key))
    #expect(
      SetupFlowCopy.serverValidationFailureText(for: url, message: failure)
        == "\(failure.text)\n\(hint)")
    let remote = try #require(URL(string: "https://books.example.com"))
    #expect(SetupFlowCopy.serverValidationFailureText(for: remote, message: failure) == failure.text)
  }

  @Test("the failed state's copy carries the hint")
  @MainActor
  func stateCopyCarriesTheHint() throws {
    let url = try #require(URL(string: "https://192.168.1.10"))
    let failure = SetupFlowCopy.recoveryMessage(for: .unreachable)
    let state = SetupFlowModel.State.serverValidationFailed(
      url: url, customHeaders: [:], message: failure)
    #expect(state.copyText == SetupFlowCopy.serverValidationFailureText(for: url, message: failure))
    #expect(state.copyText != failure.text)
  }
}
