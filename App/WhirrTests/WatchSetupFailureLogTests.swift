import ABSApi
import Foundation
import SyncEngine
import Testing

@testable import Whirr

/// The public half of a Watch setup failure log line must name the cause well enough to help a
/// listener from a problem report, and carry nothing a server address or credential could reach.
@Suite("Watch setup failure log")
struct WatchSetupFailureLogTests {
  @Test func rejectedPasswordIsNamed() {
    #expect(WatchSetupFailureLog.label(for: APIError.unauthorized) == "APIError.unauthorized")
  }

  @Test func serverStatusCodesAreKept() {
    #expect(
      WatchSetupFailureLog.label(for: APIError.serverFailure(statusCode: 502))
        == "APIError.serverFailure(502)")
    #expect(
      WatchSetupFailureLog.label(for: APIError.unexpectedStatus(statusCode: 302))
        == "APIError.unexpectedStatus(302)")
  }

  @Test func incompatibleServerNamesBothVersions() {
    let label = WatchSetupFailureLog.label(
      for: APIError.incompatibleServer(
        required: ABSServerVersion(2, 35, 1), detected: ABSServerVersion(2, 20, 0)))
    #expect(label == "APIError.incompatibleServer(required: 2.35.1, detected: 2.20.0)")
  }

  @Test func urlErrorsKeepOnlyTheirCode() throws {
    let url = try #require(URL(string: "https://books.example.test/login"))
    let error = URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: url])
    let label = WatchSetupFailureLog.label(for: error)
    #expect(label == "URLError(-1004)")
    #expect(!label.contains("books.example.test"))
  }

  @Test func lifecycleErrorsAreNamedByCase() {
    #expect(
      WatchSetupFailureLog.label(for: AccountLifecycleError.invalidCredentials)
        == "AccountLifecycleError.invalidCredentials")
  }

  @Test func enumPayloadsAreDropped() throws {
    let target = try #require(URL(string: "https://books.example.test/elsewhere"))
    let label = WatchSetupFailureLog.label(for: AccountLifecycleError.redirected(target: target))
    #expect(label == "AccountLifecycleError.redirected")
  }

  @Test func otherErrorsGiveOnlyTheirTypeName() {
    let label = WatchSetupFailureLog.label(for: LeakyError(detail: "https://books.example.test"))
    #expect(label == "LeakyError")
  }
}

private struct LeakyError: Error, CustomStringConvertible {
  let detail: String
  var description: String { detail }
}
