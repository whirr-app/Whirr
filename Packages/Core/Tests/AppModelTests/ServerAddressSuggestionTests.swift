import AppModel
import Foundation
import Testing

/// After a failed check of a home server, setup offers at most one alternative address, which
/// the user taps to try. It never offers both, never for a public host, and never tries one itself.
@Suite("Server address suggestion")
struct ServerAddressSuggestionTests {

  @Test(
    "an https failure at a local host suggests the same address over http",
    arguments: [
      ("https://192.168.1.20:13378", RecoveryMessage.Key.unreachable, "Try http://192.168.1.20:13378"),
      ("https://192.168.1.20:13378", .httpsNotSupported, "Try http://192.168.1.20:13378"),
      ("https://nas", .generic, "Try http://nas"),
      ("https://100.101.1.2:13378/abs", .unreachable, "Try http://100.101.1.2:13378/abs"),
      ("https://[fd12::1]:13378", .httpsNotSupported, "Try http://[fd12::1]:13378"),
    ])
  func httpsFailureSuggestsHTTP(failed: String, key: RecoveryMessage.Key, title: String) throws {
    let url = try #require(URL(string: failed))
    let suggestion = try #require(ServerAddressSuggestion(failedURL: url, failure: key))
    #expect(suggestion.title == title)
    #expect(suggestion.address.scheme == .http)
  }

  @Test(
    "an unanswered http check at a local host with no port suggests port 13378",
    arguments: ["http://192.168.1.20", "http://nas.local", "http://nas/abs"])
  func portlessFailureSuggestsDockerPort(failed: String) throws {
    let url = try #require(URL(string: failed))
    let suggestion = try #require(ServerAddressSuggestion(failedURL: url, failure: .unreachable))
    #expect(suggestion.address.url.port == 13378)
    #expect(suggestion.address.scheme == .http)
  }

  @Test(
    "no suggestion for a public host, a port already given, or a server that answered",
    arguments: [
      ("https://books.example.com", RecoveryMessage.Key.unreachable),
      ("https://my-nas.tail1234.ts.net", .unreachable),
      ("http://192.168.1.20:8080", .unreachable),
      ("https://192.168.1.20:13378", .tlsUntrusted),
      ("https://192.168.1.20:13378", .notFoundAtPath),
      ("http://192.168.1.20", .notAudiobookshelfServer),
      ("http://192.168.1.20", .httpsNotSupported),
    ])
  func noSuggestion(failed: String, key: RecoveryMessage.Key) throws {
    let url = try #require(URL(string: failed))
    #expect(ServerAddressSuggestion(failedURL: url, failure: key) == nil)
  }

  @Test("the failed state exposes the suggestion; an unreadable address has none")
  @MainActor
  func stateExposesTheSuggestion() throws {
    let url = try #require(URL(string: "https://192.168.1.20:13378"))
    let failed = SetupFlowModel.State.serverValidationFailed(
      url: url, customHeaders: [:], message: SetupFlowCopy.recoveryMessage(for: .unreachable))
    #expect(failed.serverSuggestion?.title == "Try http://192.168.1.20:13378")

    let unreadable = SetupFlowModel.State.serverValidationFailed(
      url: nil, customHeaders: [:], message: SetupFlowCopy.recoveryMessage(for: .malformedURL))
    #expect(unreadable.serverSuggestion == nil)
    #expect(SetupFlowModel.State.idle.serverSuggestion == nil)
  }
}
