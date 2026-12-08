import CoreSupport
import Foundation
import StoreKit
import os

/// StoreKit 2, untouched by tests. Tips are consumables: each is finished once seen, verified or
/// not, so StoreKit stops redelivering it; only a verified one is thanked.
final class StoreKitTipBackend: TipStoreBackend {
  private var loaded: [String: Product] = [:]

  var canMakePayments: Bool { AppStore.canMakePayments }

  func products(for ids: [String]) async throws -> [TipProduct] {
    let products = try await Product.products(for: ids)
    loaded = Dictionary(products.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return products.map {
      TipProduct(id: $0.id, displayName: $0.displayName, displayPrice: $0.displayPrice, price: $0.price)
    }
  }

  func purchase(productID: String) async throws -> TipPurchaseOutcome {
    guard let product = loaded[productID] else { return .failed }
    switch try await product.purchase() {
    case .success(let verification):
      return await Self.finish(verification) ? .thanked : .failed
    case .pending:
      return .pending
    case .userCancelled:
      return .cancelled
    @unknown default:
      return .failed
    }
  }

  func isTestEnvironment() async -> Bool {
    guard let result = try? await AppTransaction.shared else { return false }
    // Display only: an unverified payload still says where the build came from.
    return result.unsafePayloadValue.environment != .production
  }

  /// Finishes tip transactions StoreKit delivers outside a purchase call, for the life of the
  /// process. Started once at launch.
  static func listen(onTip: @escaping @MainActor () -> Void) async {
    let tipIDs = Set(TipJarStore.productIDs)
    for await update in Transaction.updates {
      guard tipIDs.contains(update.unsafePayloadValue.productID) else { continue }
      if await finish(update) { onTip() }
    }
  }

  /// Returns whether the transaction verified.
  private static func finish(_ verification: VerificationResult<Transaction>) async -> Bool {
    switch verification {
    case .verified(let transaction):
      await transaction.finish()
      return true
    case .unverified(let transaction, _):
      TipJarLog.unverified()
      await transaction.finish()
      return false
    }
  }
}

enum TipJarLog {
  private static let log = CoreLogging.logger(category: "TipJar")

  static func failure(_ step: StaticString, _ error: any Error) {
    log.error("Tip \(step, privacy: .public) failed: \(String(describing: type(of: error)), privacy: .public)")
  }

  static func unverified() {
    log.error("Tip transaction failed verification")
  }
}
