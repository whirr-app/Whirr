#if DEBUG || PERF_INVESTIGATION
  import AppModel
  import Foundation
  import SwiftUI

  /// Home with each tip card showing, over canned products that thank without StoreKit. The cards
  /// are reached by days in use alone, so they show with no time saved.
  extension UIHarnessRootView {
    func homeTipPromptBody(stage: TipPromptStage) -> some View {
      homeBody
        .environment(\.tipJar, HarnessTipJar.store(for: stage))
    }
  }

  @MainActor
  enum HarnessTipJar {
    static func store(for stage: TipPromptStage) -> TipJarStore {
      let marker = HarnessTipMarker()
      marker.firstAnswered = stage == .second
      let days = stage == .second ? 130 : 40
      let firstSeen = Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .now
      return TipJarStore(
        backend: HarnessTipBackend(), marking: marker, recordFirstSeen: { _ in firstSeen })
    }
  }

  final class HarnessTipMarker: TipPromptMarking {
    var firstAnswered = false
    var secondAnswered = false
    var finished = false
    func markFirstAnswered() { firstAnswered = true }
    func markSecondAnswered() { secondAnswered = true }
    func markFinished() { finished = true }
  }

  final class HarnessTipBackend: TipStoreBackend {
    let canMakePayments = true

    func products(for ids: [String]) async throws -> [TipProduct] {
      zip(ids, [("Small Tip", "£2.99", 2.99), ("Medium Tip", "£4.99", 4.99), ("Large Tip", "£9.99", 9.99)])
        .map { id, tip in
          TipProduct(id: id, displayName: tip.0, displayPrice: tip.1, price: Decimal(tip.2))
        }
    }

    func purchase(productID: String) async throws -> TipPurchaseOutcome {
      try? await Task.sleep(for: .milliseconds(400))
      return .thanked
    }

    func isTestEnvironment() async -> Bool { true }
  }
#endif
