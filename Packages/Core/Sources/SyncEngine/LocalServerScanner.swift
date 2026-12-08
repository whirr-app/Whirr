import ABSApi
import CoreSupport
import Foundation

/// The device's IPv4 address on its Wi-Fi network, as the App's interface reader found it.
public struct LocalIPv4Address: Sendable, Hashable, CustomStringConvertible {
  public let octets: [UInt8]

  /// Nil unless there are exactly four octets.
  public init?(octets: [UInt8]) {
    guard octets.count == 4 else { return nil }
    self.octets = octets
  }

  public var description: String { octets.map(String.init).joined(separator: ".") }

  /// "192.168.1.x": the /24 the scan covers, for the sheet's footer.
  public var subnetLabel: String { octets.prefix(3).map(String.init).joined(separator: ".") + ".x" }

  /// Every other host address in this address's /24: .1 to .254 without the device itself.
  /// Only the /24 is swept, even when the netmask is wider.
  var subnetPeers: [LocalIPv4Address] {
    (1...254).compactMap { last -> LocalIPv4Address? in
      guard last != Int(octets[3]) else { return nil }
      return LocalIPv4Address(octets: Array(octets.prefix(3)) + [UInt8(last)])
    }
  }
}

/// An Audiobookshelf server that answered the scan.
public struct DiscoveredServer: Sendable, Hashable, Identifiable {
  /// `http://<ip>:<port>`: the scan never tries `https`, which a LAN server almost always serves
  /// with a self-signed certificate the system refuses (SECURITY.md rule 4).
  public let url: URL
  public let address: LocalIPv4Address
  public let serverVersion: String
  /// False below the supported floor, so the sheet can say it needs an update.
  public let isSupportedVersion: Bool
  /// False when the server has no user yet; choosing it then explains that.
  public let isInitialized: Bool

  public var id: URL { url }

  public init(
    url: URL, address: LocalIPv4Address, serverVersion: String, isSupportedVersion: Bool,
    isInitialized: Bool
  ) {
    self.url = url
    self.address = address
    self.serverVersion = serverVersion
    self.isSupportedVersion = isSupportedVersion
    self.isInitialized = isInitialized
  }
}

/// One `/status` probe. Throws or returns whatever answered; the scanner decides what counts.
public protocol LocalServerProbing: Sendable {
  func probeStatus(at url: URL) async throws -> ServerStatus
}

public protocol LocalServerScanning: Sendable {
  /// Probes every other host in `device`'s /24 on `port` and yields each Audiobookshelf server as
  /// it answers. Finishes when every probe has; cancelling the consumer stops new probes.
  func scan(subnetOf device: LocalIPv4Address, port: Int) -> AsyncStream<DiscoveredServer>
}

/// The setup screen's "Find on my network" sweep (ARCHITECTURE.md §2, the ninth exception). ABS
/// advertises nothing over Bonjour, so this is a bounded unicast sweep: the device's own /24, one
/// port, `GET /status` only, at most `maximumInFlight` at once, each with a short timeout and a
/// small body cap. It sends no token and no proxy header, follows no redirect, stores nothing, and
/// logs no address. It runs only when the user taps the link.
public struct LocalServerScanner: LocalServerScanning {
  public static let maximumInFlight = 32
  public static let probeTimeout: TimeInterval = 1.5
  public static let maximumProbeBytes = 16 * 1024

  private static let logger = CoreLogging.logger(category: "local-server-scan")

  private let prober: any LocalServerProbing
  private let maximumInFlight: Int

  public init(prober: any LocalServerProbing, maximumInFlight: Int = Self.maximumInFlight) {
    self.prober = prober
    self.maximumInFlight = max(1, maximumInFlight)
  }

  /// The production sweep: one unbound client per host, each with its own request gate, so the
  /// gate's four permits never serialise the sweep; the scanner's own width bounds it instead.
  public static func production() -> LocalServerScanner {
    LocalServerScanner(prober: ABSStatusProber())
  }

  public func scan(subnetOf device: LocalIPv4Address, port: Int) -> AsyncStream<DiscoveredServer> {
    let hosts = device.subnetPeers
    let prober = prober
    let width = maximumInFlight
    return AsyncStream { continuation in
      let task = Task {
        await withTaskGroup(of: DiscoveredServer?.self) { group in
          var pending = hosts.makeIterator()
          func addNext() -> Bool {
            guard Task.isCancelled == false, let host = pending.next() else { return false }
            group.addTask { await Self.probe(host, port: port, using: prober) }
            return true
          }
          for _ in 0..<width {
            if addNext() == false { break }
          }
          var found = 0
          while let result = await group.next() {
            if let result {
              found += 1
              continuation.yield(result)
            }
            _ = addNext()
          }
          Self.logger.info("local scan finished: found=\(found, privacy: .public)")
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Counts a host only when it names itself Audiobookshelf. Anything else, any error and any
  /// silence is ignored.
  static func probe(
    _ host: LocalIPv4Address, port: Int, using prober: any LocalServerProbing
  ) async -> DiscoveredServer? {
    guard let url = URL(string: "http://\(host):\(port)"),
      let status = try? await prober.probeStatus(at: url),
      status.app?.caseInsensitiveCompare("audiobookshelf") == .orderedSame
    else { return nil }
    let isSupported = (try? ABSServerCompatibilityGate.validate(serverVersion: status.serverVersion)) != nil
    return DiscoveredServer(
      url: url, address: host, serverVersion: status.serverVersion, isSupportedVersion: isSupported,
      isInitialized: status.isInitialized != false)
  }
}

/// The production probe: an unbound client for one host with an empty token store, so no
/// credential can be attached, and no custom-header store, so no proxy header can be either.
struct ABSStatusProber: LocalServerProbing {
  func probeStatus(at url: URL) async throws -> ServerStatus {
    let server = try ABSServerConfig(url: url)
    let client = ABSClient.production(server: server, tokenStore: InMemoryTokenStore())
    return try await client.probeServerStatus(
      timeout: LocalServerScanner.probeTimeout, maximumResponseBytes: LocalServerScanner.maximumProbeBytes)
  }
}
