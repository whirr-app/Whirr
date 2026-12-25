import AppModel
import Persistence
import WidgetProtocol

/// What a widget publication is bound to. The connected app binds the account; the podcasts-only
/// mode has no account row, so it binds this device's own install token instead of inventing one.
///
/// Both cases produce a `WidgetAccountStamp`, but the hashes never overlap: the device hashes are
/// domain-separated from `CompanionCatalogueBuilder.identityHashes(for:)`. A publication for one
/// therefore clears the other's token map and covers, exactly as an account switch does.
enum WidgetBindingIdentity: Sendable {
  case account(AccountIdentity)
  /// The random Keychain install token, which carries no user data and never leaves the device.
  case device(installToken: String)

  func stamp() throws -> WidgetAccountStamp {
    switch self {
    case .account(let identity):
      let hashes = CompanionCatalogueBuilder.identityHashes(for: identity)
      return try WidgetAccountStamp(
        accountIdentityHash: hashes.account, serverIdentityHash: hashes.server)
    case .device(let token):
      let hashes = CompanionCatalogueBuilder.deviceIdentityHashes(token: token)
      return try WidgetAccountStamp(
        accountIdentityHash: hashes.account, serverIdentityHash: hashes.server)
    }
  }
}
