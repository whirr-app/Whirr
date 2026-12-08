import AppModel
import Foundation
import Testing

@testable import Whirr

@MainActor
@Suite("Tip Jar store")
struct TipJarStoreTests {
  final class FakeBackend: TipStoreBackend {
    var canMakePayments = true
    var available: [TipProduct] = []
    var loadError: (any Error)?
    var outcome: TipPurchaseOutcome = .thanked
    var purchaseError: (any Error)?
    var testEnvironment = false
    private(set) var loadCount = 0

    func products(for ids: [String]) async throws -> [TipProduct] {
      loadCount += 1
      if let loadError { throw loadError }
      return available.filter { ids.contains($0.id) }
    }

    func purchase(productID: String) async throws -> TipPurchaseOutcome {
      if let purchaseError { throw purchaseError }
      return outcome
    }

    func isTestEnvironment() async -> Bool { testEnvironment }
  }

  final class Marker: TipPromptMarking {
    var firstAnswered = false
    var secondAnswered = false
    var finished = false
    func markFirstAnswered() { firstAnswered = true }
    func markSecondAnswered() { secondAnswered = true }
    func markFinished() { finished = true }
  }

  struct Failure: Error {}

  private static func tip(_ size: String, _ price: Decimal) -> TipProduct {
    TipProduct(
      id: "com.remoteconcern.whirr.tip.\(size)", displayName: size, displayPrice: "£\(price)",
      price: price)
  }

  private static let all = [tip("large", 9.99), tip("small", 2.99), tip("medium", 4.99)]

  private func makeStore(_ configure: (FakeBackend) -> Void = { _ in }) -> (
    TipJarStore, FakeBackend, Marker
  ) {
    let backend = FakeBackend()
    backend.available = Self.all
    configure(backend)
    let marker = Marker()
    return (TipJarStore(backend: backend, marking: marker), backend, marker)
  }

  @Test("the tips load cheapest first and the store can sell")
  func loadsSorted() async {
    let (store, _, _) = makeStore()
    await store.load()
    #expect(store.products.map(\.price) == [2.99, 4.99, 9.99])
    #expect(store.canSell)
  }

  @Test("a device not allowed to pay, no products, or a failed load cannot sell")
  func unavailable() async {
    for configure: (FakeBackend) -> Void in [
      { $0.canMakePayments = false }, { $0.available = [] }, { $0.loadError = Failure() },
    ] {
      let (store, _, _) = makeStore(configure)
      await store.load()
      #expect(store.phase == .unavailable)
      #expect(store.canSell == false)
    }
  }

  @Test("a loaded store does not load again, and an unavailable one may retry")
  func loadOnce() async {
    let (store, backend, _) = makeStore { $0.loadError = Failure() }
    await store.load()
    backend.loadError = nil
    await store.load()
    await store.load()
    #expect(backend.loadCount == 2)
    #expect(store.canSell)
  }

  @Test("a tip thanks the listener and ends the prompt for good")
  func thanked() async {
    let (store, _, marker) = makeStore()
    await store.load()
    await store.purchase(store.products[0])
    #expect(store.lastOutcome == .thanked)
    #expect(marker.finished)
    #expect(store.purchasing == nil)
  }

  @Test("pending, cancelled, unverified and failed purchases leave the prompt as it was")
  func notThanked() async {
    for outcome in [TipPurchaseOutcome.pending, .cancelled, .failed] {
      let (store, _, marker) = makeStore { $0.outcome = outcome }
      await store.load()
      await store.purchase(store.products[0])
      #expect(store.lastOutcome == outcome)
      #expect(marker.finished == false)
    }
    let (store, _, marker) = makeStore { $0.purchaseError = Failure() }
    await store.load()
    await store.purchase(store.products[0])
    #expect(store.lastOutcome == .failed)
    #expect(marker.finished == false)
  }

  @Test("a tip StoreKit delivers later, such as an approved Ask to Buy, is thanked too")
  func deliveredLater() {
    let (store, _, marker) = makeStore()
    store.noteDeliveredTip()
    #expect(store.lastOutcome == .thanked)
    #expect(marker.finished)
  }

  @Test("TestFlight and Xcode builds are flagged as test purchases")
  func testEnvironment() async {
    let (store, _, _) = makeStore { $0.testEnvironment = true }
    await store.load()
    #expect(store.isTestEnvironment)
  }
}

@MainActor
@Suite("Tip prompt preference")
struct UserDefaultsTipPromptPreferenceTests {
  private func makeDefaults() throws -> UserDefaults {
    let name = "UserDefaultsTipPromptPreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test("nothing is written until an answer, so a fresh install never pushes false to iCloud")
  func freshWritesNothing() throws {
    let defaults = try makeDefaults()
    let preference = UserDefaultsTipPromptPreference(defaults: defaults)
    #expect(preference.firstAnswered == false && preference.finished == false)
    for key in UserDefaultsTipPromptPreference.syncedKeys {
      #expect(defaults.object(forKey: key) == nil)
    }
  }

  @Test("answers persist as true")
  func answersPersist() throws {
    let defaults = try makeDefaults()
    UserDefaultsTipPromptPreference(defaults: defaults).markFirstAnswered()
    UserDefaultsTipPromptPreference(defaults: defaults).markFinished()
    let reopened = UserDefaultsTipPromptPreference(defaults: defaults)
    #expect(reopened.firstAnswered && reopened.finished && reopened.secondAnswered == false)
  }

  @Test("first seen is recorded once and then kept")
  func firstSeenOnce() throws {
    let defaults = try makeDefaults()
    let preference = UserDefaultsTipPromptPreference(defaults: defaults)
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(preference.firstSeen(recordingIfAbsent: start) == start)
    #expect(preference.firstSeen(recordingIfAbsent: start.addingTimeInterval(86_400)) == start)
  }
}

@MainActor
@Suite("Tip prompt stage on Home")
struct TipJarStorePromptStageTests {
  private static let calendar = Calendar(identifier: .gregorian)
  private static let start = Date(timeIntervalSince1970: 1_700_000_000)

  private func makeStore(
    firstSeen: Date, canMakePayments: Bool = true
  ) -> (TipJarStore, TipJarStoreTests.FakeBackend, TipJarStoreTests.Marker) {
    let backend = TipJarStoreTests.FakeBackend()
    backend.canMakePayments = canMakePayments
    backend.available = [
      TipProduct(
        id: "com.remoteconcern.whirr.tip.small", displayName: "Small", displayPrice: "£2.99",
        price: 2.99)
    ]
    let marker = TipJarStoreTests.Marker()
    let store = TipJarStore(backend: backend, marking: marker, recordFirstSeen: { _ in firstSeen })
    return (store, backend, marker)
  }

  private func days(_ count: Int) -> Date {
    Self.calendar.date(byAdding: .day, value: count, to: Self.start)!
  }

  @Test("a due card loads the store and shows")
  func dueCardShows() async {
    let (store, backend, _) = makeStore(firstSeen: Self.start)
    let stage = await store.promptStage(
      timeSaved: .init(ads: 3600, silence: 0, speed: 0), now: days(8), calendar: Self.calendar)
    #expect(stage == .first)
    #expect(backend.loadCount == 1)
  }

  @Test("a card not yet due makes no StoreKit request")
  func notDueSkipsStore() async {
    let (store, backend, _) = makeStore(firstSeen: Self.start)
    let stage = await store.promptStage(
      timeSaved: .init(ads: 3600, silence: 0, speed: 0), now: days(3), calendar: Self.calendar)
    #expect(stage == .none)
    #expect(backend.loadCount == 0)
  }

  @Test("a due card that cannot be paid for is not shown")
  func cannotPay() async {
    let (store, _, _) = makeStore(firstSeen: Self.start, canMakePayments: false)
    let stage = await store.promptStage(timeSaved: .zero, now: days(40), calendar: Self.calendar)
    #expect(stage == .none)
  }

  @Test("an answer goes to the marker")
  func answerMarks() {
    let (store, _, marker) = makeStore(firstSeen: Self.start)
    store.answer(.dontAskAgain, at: .first)
    #expect(marker.firstAnswered && marker.finished)
  }
}
