import AppModel
import Foundation
import SyncEngine
import TestSupport
import Testing

/// The scan sheet's states: results arriving, nothing found, not on Wi-Fi, a port change
/// replacing results, and Stop keeping what answered.
@Suite("Server scan model")
@MainActor
struct ServerScanModelTests {

  private static let device = LocalIPv4Address(octets: [192, 168, 1, 37])!

  @Test("found servers are listed in address order with name, address and version")
  func listsFoundServers() async {
    let scanner = FakeScanner(results: [Self.server(30, version: "2.38.0"), Self.server(4, version: "2.10.0")])
    let model = ServerScanModel(
      scanner: scanner, addressReader: FixedAddress(Self.device), nameResolver: FixedNames([4: "nas"]))

    model.start()
    #expect(model.phase == .scanning)
    #expect(model.copy == .results(footer: "Looking on 192.168.1.x…"))
    await model.waitForScan()

    #expect(model.phase == .finished)
    #expect(model.rows.map(\.title) == ["nas", "192.168.1.30"])
    #expect(model.rows.map(\.detail) == ["192.168.1.4 · 2.10.0", "192.168.1.30 · 2.38.0"])
    #expect(model.rows.map(\.needsUpdate) == [true, false])
    #expect(model.copy == .results(footer: nil))
    #expect(scanner.requests == [FakeScanner.Request(device: Self.device, port: 13378)])
  }

  @Test("an empty sweep says nothing answered on that port, with the permission hint")
  func nothingFound() async {
    let model = ServerScanModel(scanner: FakeScanner(results: []), addressReader: FixedAddress(Self.device))

    model.start()
    await model.waitForScan()

    #expect(
      model.copy
        == .nothingFound(
          title: "Nothing answered on port 13378", body: ServerScanCopy.noneBody,
          hint: ServerScanCopy.localNetworkHint))
  }

  @Test("without a Wi-Fi address nothing is swept")
  func noWiFi() async {
    let scanner = FakeScanner(results: [Self.server(4)])
    let model = ServerScanModel(scanner: scanner, addressReader: FixedAddress(nil))

    model.start()

    #expect(model.phase == .noWiFi)
    #expect(model.copy == .noWiFi(title: ServerScanCopy.noWiFiTitle, body: ServerScanCopy.noWiFiBody))
    #expect(scanner.requests.isEmpty)
  }

  @Test("changing the port and searching again replaces the results")
  func portChangeReplacesResults() async {
    let scanner = FakeScanner(results: [Self.server(4)])
    let model = ServerScanModel(scanner: scanner, addressReader: FixedAddress(Self.device))
    model.start()
    await model.waitForScan()
    #expect(model.rows.count == 1)

    scanner.results = []
    model.portText = "8080"
    #expect(ServerScanCopy.searchPort(model.port) == "Search port 8080")
    model.start()
    await model.waitForScan()

    #expect(model.rows.isEmpty)
    #expect(model.scannedPort == 8080)
    #expect(scanner.requests.map(\.port) == [13378, 8080])
  }

  @Test("an invalid port cannot start a sweep", arguments: ["", "0", "65536", "http", "-1"])
  func invalidPortDoesNothing(text: String) {
    let scanner = FakeScanner(results: [])
    let model = ServerScanModel(scanner: scanner, addressReader: FixedAddress(Self.device))
    model.portText = text

    model.start()

    #expect(model.port == nil)
    #expect(model.phase == .idle)
    #expect(scanner.requests.isEmpty)
  }

  @Test("Stop ends the sweep and keeps what already answered")
  func stopKeepsResults() async {
    let scanner = FakeScanner(results: [Self.server(4)], holdsOpen: true)
    let model = ServerScanModel(scanner: scanner, addressReader: FixedAddress(Self.device))

    model.start()
    _ = await awaitCondition("the first server is listed") { model.rows.isEmpty == false }
    model.stop()

    #expect(model.phase == .finished)
    #expect(model.rows.count == 1)
    await model.waitForScan()
    #expect(model.phase == .finished)
  }

  private static func server(_ last: UInt8, version: String = "2.38.0") -> DiscoveredServer {
    let address = LocalIPv4Address(octets: [192, 168, 1, last])!
    return DiscoveredServer(
      url: URL(string: "http://\(address):13378")!, address: address, serverVersion: version,
      isSupportedVersion: version != "2.10.0", isInitialized: true)
  }
}

@MainActor
private final class FakeScanner: LocalServerScanning {
  struct Request: Equatable {
    let device: LocalIPv4Address
    let port: Int
  }

  var results: [DiscoveredServer]
  let holdsOpen: Bool
  private(set) var requests: [Request] = []

  init(results: [DiscoveredServer], holdsOpen: Bool = false) {
    self.results = results
    self.holdsOpen = holdsOpen
  }

  nonisolated func scan(subnetOf device: LocalIPv4Address, port: Int) -> AsyncStream<DiscoveredServer> {
    MainActor.assumeIsolated {
      requests.append(Request(device: device, port: port))
      let results = results
      let holdsOpen = holdsOpen
      return AsyncStream { continuation in
        for result in results { continuation.yield(result) }
        if holdsOpen == false { continuation.finish() }
      }
    }
  }
}

private struct FixedAddress: LocalNetworkAddressReading {
  let address: LocalIPv4Address?
  init(_ address: LocalIPv4Address?) { self.address = address }
  func wifiIPv4Address() -> LocalIPv4Address? { address }
}

private struct FixedNames: LocalHostNameResolving {
  let names: [UInt8: String]
  init(_ names: [UInt8: String]) { self.names = names }
  func hostName(for address: LocalIPv4Address) async -> String? { names[address.octets[3]] }
}
