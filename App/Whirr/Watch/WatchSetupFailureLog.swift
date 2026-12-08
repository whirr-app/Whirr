import ABSApi
import CoreSupport
import Foundation
import SyncEngine
import os

/// Why a Watch setup attempt failed, in the unified log a problem report collects. Each line names
/// the step and a closed label for the error, both public, and keeps the error's own description
/// private, because a URL error or a redirect can carry the server address.
enum WatchSetupFailureLog {
  nonisolated static let logger = CoreLogging.logger(category: "watch-setup")

  nonisolated static func record(step: StaticString, _ error: any Error) {
    logger.error(
      """
      watch setup \(step, privacy: .public) failed: \(label(for: error), privacy: .public) \
      detail=\(String(describing: error), privacy: .private)
      """)
  }

  /// A failure that throws nothing useful of its own. `reason` is a fixed sentence of ours.
  nonisolated static func record(step: StaticString, reason: StaticString) {
    logger.error(
      "watch setup \(step, privacy: .public) failed: \(String(describing: reason), privacy: .public)")
  }

  /// The setup ended showing `message`, which is always the app's own copy.
  nonisolated static func recordOutcome(_ message: String) {
    logger.notice("watch setup ended: \(message, privacy: .public)")
  }

  /// Runs one setup step, recording its failure before passing it on unchanged.
  static func step<T>(_ step: StaticString, _ body: () async throws -> T) async throws -> T {
    do {
      return try await body()
    } catch {
      record(step: step, error)
      throw error
    }
  }

  /// A label that can be logged publicly: the case of an API error with its status code or
  /// versions, a URL error's code, an enum's case without its payload, or otherwise the type name.
  nonisolated static func label(for error: any Error) -> String {
    if let apiError = error as? APIError { return "APIError.\(apiCase(apiError))" }
    if let urlError = error as? URLError { return "URLError(\(urlError.code.rawValue))" }
    let typeName = String(describing: type(of: error))
    let mirror = Mirror(reflecting: error)
    guard mirror.displayStyle == .enum else { return typeName }
    if let caseName = mirror.children.first?.label { return "\(typeName).\(caseName)" }
    // A payload-free case prints as its name only for types known to have no description of their
    // own; any other type could print whatever it holds.
    guard error is AccountLifecycleError || error is OIDCLoginError || error is WatchPhoneSetupModel.SetupFailure
    else { return typeName }
    return "\(typeName).\(String(describing: error))"
  }

  nonisolated private static func apiCase(_ error: APIError) -> String {
    switch error {
    case .transport: "transport"
    case .badRequest: "badRequest"
    case .unauthorized: "unauthorized"
    case .forbidden: "forbidden"
    case .notFound: "notFound"
    case .payloadTooLarge: "payloadTooLarge"
    case .rateLimited: "rateLimited"
    case .serverFailure(let statusCode): "serverFailure(\(statusCode))"
    case .unexpectedStatus(let statusCode): "unexpectedStatus(\(statusCode))"
    case .decoding: "decoding"
    case .ambiguousLocalSessionResponse: "ambiguousLocalSessionResponse"
    case .incompatibleServer(let required, let detected):
      "incompatibleServer(required: \(required), detected: \(detected.map(String.init(describing:)) ?? "unknown"))"
    case .invalidServerConfiguration(let issue): "invalidServerConfiguration(\(issue))"
    case .cancelled: "cancelled"
    }
  }
}
