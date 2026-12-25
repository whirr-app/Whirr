import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#endif

public struct WatchAccountStamp: Codable, Sendable, Equatable, Hashable {
  public let accountIdentityHash: String
  public let serverIdentityHash: String

  public init(accountIdentityHash: String, serverIdentityHash: String) throws {
    guard Self.isSafeIdentity(accountIdentityHash), Self.isSafeIdentity(serverIdentityHash) else {
      throw WatchProtocolCodingError.invalidValue
    }
    self.accountIdentityHash = accountIdentityHash
    self.serverIdentityHash = serverIdentityHash
  }

  private static func isSafeIdentity(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= WatchProtocolVersion.maxMetadataStringBytes
      && !value.contains("://") && !WatchProtocolValidation.containsControlCharacter(value)
  }

  private enum CodingKeys: String, CodingKey { case accountIdentityHash, serverIdentityHash }
  public func validate() throws {
    guard Self.isSafeIdentity(accountIdentityHash), Self.isSafeIdentity(serverIdentityHash) else {
      throw WatchProtocolCodingError.invalidValue
    }
  }
}

extension WatchAccountStamp {
  /// The one recipe both devices use; the inputs are the normalized server identity and the
  /// server user ID, never a token, password or user-facing URL.
  public static func authenticated(serverIdentity: String, userID: String) throws -> WatchAccountStamp {
    #if canImport(CryptoKit)
      return try WatchAccountStamp(
        accountIdentityHash: sha256Hex("\(serverIdentity)\u{1F}\(userID)"),
        serverIdentityHash: sha256Hex(serverIdentity))
    #else
      throw WatchProtocolCodingError.cryptographyUnavailable
    #endif
  }

  /// The Watch install's own identity, for what the Watch holds with no account: its received
  /// copies and the playing report for one (ADR 0022). The domain tag keeps it apart from every
  /// account stamp; the phone derives the same value from the install id in the Watch's inventory.
  public static func device(installID: String) throws -> WatchAccountStamp {
    guard !installID.isEmpty else { throw WatchProtocolCodingError.invalidValue }
    #if canImport(CryptoKit)
      return try WatchAccountStamp(
        accountIdentityHash: sha256Hex("\(deviceDomain)\u{1F}\(installID)"),
        serverIdentityHash: deviceServerIdentityHash)
    #else
      throw WatchProtocolCodingError.cryptographyUnavailable
    #endif
  }

  /// Whether this is a device stamp rather than an account's.
  public var isDevice: Bool {
    #if canImport(CryptoKit)
      serverIdentityHash == Self.deviceServerIdentityHash
    #else
      false
    #endif
  }

  private static let deviceDomain = "whirr.watch.device"

  #if canImport(CryptoKit)
    private static let deviceServerIdentityHash = sha256Hex(deviceDomain)

    private static func sha256Hex(_ value: String) -> String {
      SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
  #endif
}
