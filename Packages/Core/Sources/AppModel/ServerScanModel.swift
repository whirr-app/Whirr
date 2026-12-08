import Foundation
import Observation
import SyncEngine

/// Reads the device's Wi-Fi IPv4 address. The App implements it over `getifaddrs`, which Core does
/// not call (ARCHITECTURE.md §1).
public protocol LocalNetworkAddressReading: Sendable {
  /// Nil on cellular only, or with no IPv4 Wi-Fi address.
  func wifiIPv4Address() -> LocalIPv4Address?
}

/// Looks up a found server's name, for display only. Nil when the network has none for it.
public protocol LocalHostNameResolving: Sendable {
  func hostName(for address: LocalIPv4Address) async -> String?
}

/// The "Find on my network" sheet's state: owned by the setup screen, not more cases on
/// `SetupFlowModel.State`. It starts a sweep only when asked, keeps nothing once the sheet goes,
/// and never sends a found address anywhere: choosing one hands it to setup like typed text.
@MainActor
@Observable
public final class ServerScanModel {
  public enum Phase: Sendable, Equatable {
    case idle
    case scanning
    /// The sweep ended, by finishing or by Stop. `servers` holds whatever answered.
    case finished
    case noWiFi
  }

  public struct Row: Sendable, Equatable, Identifiable {
    public let server: DiscoveredServer
    /// The network's name for the host, else its IP.
    public let title: String
    /// "192.168.1.20 · 2.38.0".
    public let detail: String
    public var needsUpdate: Bool { server.isSupportedVersion == false }
    public var id: URL { server.id }
  }

  public static let defaultPort = 13378

  public private(set) var phase: Phase = .idle
  public private(set) var rows: [Row] = []
  /// The /24 being or last swept, "192.168.1.x".
  public private(set) var subnetLabel: String?
  /// The port the latest sweep used, for "Nothing answered on port N".
  public private(set) var scannedPort = ServerScanModel.defaultPort
  /// Bound to the sheet's Port field.
  public var portText = String(ServerScanModel.defaultPort)

  @ObservationIgnored private let scanner: any LocalServerScanning
  @ObservationIgnored private let addressReader: any LocalNetworkAddressReading
  @ObservationIgnored private let nameResolver: (any LocalHostNameResolving)?
  @ObservationIgnored private var scanTask: Task<Void, Never>?

  public init(
    scanner: any LocalServerScanning, addressReader: any LocalNetworkAddressReading,
    nameResolver: (any LocalHostNameResolving)? = nil
  ) {
    self.scanner = scanner
    self.addressReader = addressReader
    self.nameResolver = nameResolver
  }

  /// The port field's value when it is a valid port, else nil, which disables searching.
  public var port: Int? {
    guard let value = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(value)
    else { return nil }
    return value
  }

  public var copy: ServerScanCopy.State { ServerScanCopy.State(model: self) }

  /// Starts a sweep on the port field's port, replacing any earlier results. A no-op without a
  /// valid port.
  public func start() {
    guard let port else { return }
    scanTask?.cancel()
    rows = []
    scannedPort = port
    guard let device = addressReader.wifiIPv4Address() else {
      subnetLabel = nil
      phase = .noWiFi
      return
    }
    subnetLabel = device.subnetLabel
    phase = .scanning
    let stream = scanner.scan(subnetOf: device, port: port)
    scanTask = Task { [weak self] in
      for await server in stream {
        guard let self, Task.isCancelled == false else { return }
        await self.add(server)
      }
      guard let self, Task.isCancelled == false else { return }
      self.phase = .finished
    }
  }

  /// Stop, Cancel, or the sheet going away. Ends the sweep and keeps what answered.
  public func stop() {
    scanTask?.cancel()
    scanTask = nil
    if phase == .scanning { phase = .finished }
  }

  /// Waits for the current sweep to end. For tests.
  public func waitForScan() async {
    await scanTask?.value
  }

  private func add(_ server: DiscoveredServer) async {
    let name = await nameResolver?.hostName(for: server.address)
    guard rows.contains(where: { $0.id == server.id }) == false else { return }
    rows.append(
      Row(
        server: server, title: name ?? server.address.description,
        detail: "\(server.address) · \(server.serverVersion)"))
    rows.sort { $0.server.address.octets.lexicographicallyPrecedes($1.server.address.octets) }
  }
}
