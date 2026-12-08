import AppModel
import Darwin
import Foundation
import SyncEngine

/// The platform side of "Find on my network": the Wi-Fi interface's IPv4 address and a reverse
/// lookup for found hosts. Core only sees the protocols (ARCHITECTURE.md §1). Neither logs.
nonisolated struct WiFiAddressReader: LocalNetworkAddressReading {
  /// The Wi-Fi interface. Only its address decides what is swept: a VPN or cellular address
  /// never does.
  static let interfaceName = "en0"

  func wifiIPv4Address() -> LocalIPv4Address? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return nil }
    defer { freeifaddrs(head) }
    for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let entry = pointer.pointee
      guard String(cString: entry.ifa_name) == Self.interfaceName,
        entry.ifa_flags & UInt32(IFF_UP) != 0,
        let socketAddress = entry.ifa_addr,
        socketAddress.pointee.sa_family == UInt8(AF_INET)
      else { continue }
      let raw = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        $0.pointee.sin_addr.s_addr
      }
      let value = UInt32(bigEndian: raw)
      let octets = [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
      // A self-assigned link-local address means no DHCP lease: nothing useful to sweep.
      if octets[0] == 169 && octets[1] == 254 { continue }
      return LocalIPv4Address(octets: octets)
    }
    return nil
  }
}

/// The network's name for a found host, for the sheet's row title only.
nonisolated struct ReverseLookupResolver: LocalHostNameResolving {
  func hostName(for address: LocalIPv4Address) async -> String? {
    let octets = address.octets
    // `getnameinfo` blocks, so it runs off the caller's actor.
    return await Task.detached(priority: .utility) { Self.lookUp(octets) }.value
  }

  private static func lookUp(_ octets: [UInt8]) -> String? {
    var socketAddress = sockaddr_in()
    socketAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    socketAddress.sin_family = sa_family_t(AF_INET)
    let value = octets.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    socketAddress.sin_addr.s_addr = value.bigEndian
    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let status = withUnsafePointer(to: &socketAddress) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getnameinfo(
          $0, socklen_t(MemoryLayout<sockaddr_in>.size), &buffer, socklen_t(buffer.count), nil, 0,
          NI_NAMEREQD)
      }
    }
    guard status == 0 else { return nil }
    let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    // Show "nas", not "nas.local." or "nas.home.arpa".
    let trimmed = name.split(separator: ".").first.map(String.init) ?? name
    return trimmed.isEmpty ? nil : trimmed
  }
}

extension ServerScanModel {
  /// The sweep the setup screen offers: the real scanner on the Wi-Fi interface.
  static func production() -> ServerScanModel {
    ServerScanModel(
      scanner: LocalServerScanner.production(), addressReader: WiFiAddressReader(),
      nameResolver: ReverseLookupResolver())
  }
}
