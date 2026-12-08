import Foundation

/// Copy for "Find on my network" and its sheet. Found addresses appear only in the sheet, never in
/// a log or an error message.
public enum ServerScanCopy {
  public static let link = "Find on my network"
  public static let sheetTitle = "On this network"
  public static let cancel = "Cancel"
  public static let portLabel = "Port"
  public static let stop = "Stop"
  public static let needsUpdate = "needs an update"
  public static let notSetUp = "not set up yet"
  public static let noneBody = "Change the port and search again, or enter the address yourself."
  /// Shown under "nothing found" because a denied Local Network permission cannot be told apart
  /// from a network with no server: both are silence (SD.0 fallback).
  public static let localNetworkHint = "If Whirr isn't allowed to use the local network, allow it in Settings."
  public static let noWiFiTitle = "Not on Wi-Fi"
  public static let noWiFiBody = "Connect to the same Wi-Fi as your server."

  public static func searching(_ subnetLabel: String) -> String { "Looking on \(subnetLabel)…" }
  public static func noneTitle(port: Int) -> String { "Nothing answered on port \(port)" }
  public static func searchPort(_ port: Int?) -> String { port.map { "Search port \($0)" } ?? "Search" }

  /// What the sheet shows below the port field.
  public enum State: Sendable, Equatable {
    /// The list, with the footer line while the sweep runs.
    case results(footer: String?)
    case nothingFound(title: String, body: String, hint: String)
    case noWiFi(title: String, body: String)

    @MainActor
    init(model: ServerScanModel) {
      switch model.phase {
      case .noWiFi:
        self = .noWiFi(title: noWiFiTitle, body: noWiFiBody)
      case .finished where model.rows.isEmpty:
        self = .nothingFound(title: noneTitle(port: model.scannedPort), body: noneBody, hint: localNetworkHint)
      case .scanning:
        self = .results(footer: model.subnetLabel.map(searching))
      case .idle, .finished:
        self = .results(footer: nil)
      }
    }
  }
}
