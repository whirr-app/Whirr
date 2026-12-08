import AppModel
import Foundation
import Observation

/// One tip as the Tip Jar shows it, already localized by the App Store.
struct TipProduct: Identifiable, Equatable, Sendable {
  let id: String
  let displayName: String
  let displayPrice: String
  let price: Decimal
}

/// How a purchase ended. A tip unlocks nothing, so every outcome leaves the app as it was.
enum TipPurchaseOutcome: Equatable, Sendable {
  case thanked
  /// Waiting on Ask to Buy or a payment check. `Transaction.updates` delivers it later.
  case pending
  case cancelled
  case failed
}

/// The store as the Tip Jar needs it. `StoreKitTipBackend` is the only production conformer;
/// tests fake outcomes here, since a purchase cannot run without StoreKit.
protocol TipStoreBackend: AnyObject {
  var canMakePayments: Bool { get }
  func products(for ids: [String]) async throws -> [TipProduct]
  /// Verifies and finishes the transaction itself.
  func purchase(productID: String) async throws -> TipPurchaseOutcome
  /// True for TestFlight and Xcode builds, whose purchases are never charged.
  func isTestEnvironment() async -> Bool
}

/// The three tips, their purchase state, and the thank-you. Unavailable is never an alarm: the Tip
/// Jar says so quietly and Home shows no card.
@Observable
final class TipJarStore {
  enum Phase: Equatable {
    case idle
    case loading
    case ready
    case unavailable
  }

  static let productIDs = [
    "com.remoteconcern.whirr.tip.small",
    "com.remoteconcern.whirr.tip.medium",
    "com.remoteconcern.whirr.tip.large",
  ]

  private(set) var phase: Phase = .idle
  private(set) var products: [TipProduct] = []
  /// The product a purchase is running for; the Tip Jar dims the others.
  private(set) var purchasing: String?
  private(set) var lastOutcome: TipPurchaseOutcome?
  private(set) var isTestEnvironment = false

  /// Whether a card offering a tip could be acted on.
  var canSell: Bool { phase == .ready }

  @ObservationIgnored private let backend: any TipStoreBackend
  @ObservationIgnored let marking: any TipPromptMarking
  /// Returns the date this device first saw Home, recording `now` if there is none.
  @ObservationIgnored private let recordFirstSeen: (Date) -> Date

  init(
    backend: any TipStoreBackend, marking: any TipPromptMarking,
    recordFirstSeen: @escaping (Date) -> Date = { $0 }
  ) {
    self.backend = backend
    self.marking = marking
    self.recordFirstSeen = recordFirstSeen
  }

  /// Which card Home should show on this visit. The store is loaded only when a card is otherwise
  /// due, so a finished or first-week prompt costs no StoreKit request.
  func promptStage(timeSaved: TimeSavedTotals, now: Date, calendar: Calendar) async
    -> TipPromptStage
  {
    let firstSeen = recordFirstSeen(now)
    var inputs = TipPromptPresentation.Inputs(
      timeSaved: timeSaved,
      daysSinceFirstSeen: TipPromptPresentation.daysInUse(
        since: firstSeen, now: now, calendar: calendar),
      firstAnswered: marking.firstAnswered, secondAnswered: marking.secondAnswered,
      finished: marking.finished, isStoreAvailable: true)
    guard TipPromptPresentation.stage(for: inputs) != .none else { return .none }
    await load()
    inputs.isStoreAvailable = canSell
    return TipPromptPresentation.stage(for: inputs)
  }

  /// Records a card's answer.
  func answer(_ answer: TipPromptAnswer, at stage: TipPromptStage) {
    TipPromptPresentation.apply(answer, at: stage, to: marking)
  }

  /// Loads once; a failed load may be retried by the next caller.
  func load() async {
    guard phase == .idle || phase == .unavailable else { return }
    phase = .loading
    isTestEnvironment = await backend.isTestEnvironment()
    do {
      let loaded = try await backend.products(for: Self.productIDs)
      products = loaded.sorted { $0.price < $1.price }
      phase = backend.canMakePayments && products.isEmpty == false ? .ready : .unavailable
    } catch {
      Self.logFailure("load", error)
      products = []
      phase = .unavailable
    }
  }

  func purchase(_ product: TipProduct) async {
    guard purchasing == nil else { return }
    purchasing = product.id
    lastOutcome = nil
    defer { purchasing = nil }
    do {
      lastOutcome = try await backend.purchase(productID: product.id)
    } catch {
      Self.logFailure("purchase", error)
      lastOutcome = .failed
    }
    if lastOutcome == .thanked { marking.markFinished() }
  }

  /// A tip delivered outside a purchase call: an approved Ask to Buy, or one interrupted earlier.
  func noteDeliveredTip() {
    marking.markFinished()
    lastOutcome = .thanked
  }

  /// Type names only: a StoreKit error's description can carry product or account detail.
  private static func logFailure(_ step: StaticString, _ error: any Error) {
    TipJarLog.failure(step, error)
  }
}
