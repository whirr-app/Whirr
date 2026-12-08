import ABSApi
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import SyncEngine

/// "Find on my network" sweeps the device's own /24 on one port and lists what names itself
/// Audiobookshelf. It must stay inside that /24, stay within its width, and stop when the sheet
/// goes away.
@Suite("Local server scanner")
struct LocalServerScannerTests {

  private static let device = LocalIPv4Address(octets: [192, 168, 1, 37])!

  @Test("the sweep covers every other host of the device's /24 and nothing else")
  func coversOwnSubnetOnly() async throws {
    let prober = FakeProber { _ in throw URLError(.cannotConnectToHost) }
    let scanner = LocalServerScanner(prober: prober)

    for await _ in scanner.scan(subnetOf: Self.device, port: 13378) {}

    let hosts = prober.probedURLs.compactMap { $0.host() }
    #expect(hosts.count == 253)
    #expect(Set(hosts).count == 253)
    #expect(hosts.contains("192.168.1.37") == false)
    #expect(hosts.allSatisfy { $0.hasPrefix("192.168.1.") })
    #expect(hosts.contains("192.168.1.0") == false)
    #expect(hosts.contains("192.168.1.255") == false)
  }

  @Test("every probe is plain http on the chosen port", arguments: [13378, 8080, 80])
  func probesUseThePort(port: Int) async throws {
    let prober = FakeProber { _ in throw URLError(.cannotConnectToHost) }
    for await _ in LocalServerScanner(prober: prober).scan(subnetOf: Self.device, port: port) {}

    #expect(prober.probedURLs.allSatisfy { $0.scheme == "http" && $0.port == port && $0.path.isEmpty })
  }

  @Test("only a server that names itself Audiobookshelf is listed, with its version and state")
  func fingerprintDecidesWhatIsListed() async throws {
    let prober = FakeProber { url in
      switch url.host() {
      case "192.168.1.20": ServerStatus(serverVersion: "2.38.0", app: "audiobookshelf")
      case "192.168.1.21": ServerStatus(serverVersion: "2.10.0", app: "AudioBookshelf")
      case "192.168.1.22": ServerStatus(serverVersion: "2.38.0", app: "audiobookshelf", isInitialized: false)
      case "192.168.1.23": ServerStatus(serverVersion: "7.2", app: "SYNO.Core.Portal")
      case "192.168.1.24": ServerStatus(serverVersion: "1.0")
      default: throw URLError(.timedOut)
      }
    }

    var found: [DiscoveredServer] = []
    for await server in LocalServerScanner(prober: prober).scan(subnetOf: Self.device, port: 13378) {
      found.append(server)
    }

    let byHost = Dictionary(uniqueKeysWithValues: found.map { ($0.address.description, $0) })
    #expect(Set(byHost.keys) == ["192.168.1.20", "192.168.1.21", "192.168.1.22"])
    #expect(byHost["192.168.1.20"]?.url.absoluteString == "http://192.168.1.20:13378")
    #expect(byHost["192.168.1.20"]?.isSupportedVersion == true)
    #expect(byHost["192.168.1.21"]?.isSupportedVersion == false)
    #expect(byHost["192.168.1.22"]?.isInitialized == false)
  }

  @Test("no more than the width is ever in flight")
  func widthIsBounded() async throws {
    let inFlight = Mutex((current: 0, peak: 0))
    let prober = FakeProber { _ in
      inFlight.withLock {
        $0.current += 1
        $0.peak = max($0.peak, $0.current)
      }
      await Task.yield()
      inFlight.withLock { $0.current -= 1 }
      throw URLError(.timedOut)
    }

    for await _ in LocalServerScanner(prober: prober, maximumInFlight: 8).scan(subnetOf: Self.device, port: 13378) {}

    #expect(inFlight.withLock { $0.peak } <= 8)
    #expect(prober.probedURLs.count == 253)
  }

  @Test("results stream before the sweep finishes, and stopping ends it early")
  func cancellationStopsNewProbes() async throws {
    let prober = FakeProber { url in
      if url.host() == "192.168.1.1" { return ServerStatus(serverVersion: "2.38.0", app: "audiobookshelf") }
      do { try await Task.sleep(for: .seconds(60)) } catch {}
      throw URLError(.timedOut)
    }
    let scanner = LocalServerScanner(prober: prober, maximumInFlight: 4)

    var first: DiscoveredServer?
    for await server in scanner.scan(subnetOf: Self.device, port: 13378) {
      first = server
      break
    }

    #expect(first?.address.description == "192.168.1.1")
    await awaitQuiescence("probes stop after the consumer leaves") { String(prober.probedURLs.count) }
    #expect(prober.probedURLs.count < 253)
  }

  @Test("the probe limits are the plan's")
  func probeLimits() {
    #expect(LocalServerScanner.maximumInFlight == 32)
    #expect(LocalServerScanner.probeTimeout == 1.5)
    #expect(LocalServerScanner.maximumProbeBytes == 16 * 1024)
  }

  @Test("the subnet label names the /24")
  func subnetLabel() {
    #expect(Self.device.subnetLabel == "192.168.1.x")
    #expect(LocalIPv4Address(octets: [10, 0, 0]) == nil)
  }
}

private final class FakeProber: LocalServerProbing, Sendable {
  private let urls = Mutex<[URL]>([])
  private let answer: @Sendable (URL) async throws -> ServerStatus

  init(answer: @escaping @Sendable (URL) async throws -> ServerStatus) {
    self.answer = answer
  }

  var probedURLs: [URL] { urls.withLock { $0 } }

  func probeStatus(at url: URL) async throws -> ServerStatus {
    urls.withLock { $0.append(url) }
    return try await answer(url)
  }
}
