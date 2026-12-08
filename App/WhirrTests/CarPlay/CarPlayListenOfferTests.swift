import AppModel
import CarPlay
import Persistence
import TestSupport
import Testing

@testable import Whirr

/// Play's listen offer on the car: a book row or Resume asks
/// before starting a book read ahead of its audio, and every outcome but a found place resumes.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct CarPlayListenOfferTests {
  private let world = CarPlayTestWorld()
  private let interface = FakeCarPlayInterface()
  private let nowPlaying = FakeCarPlayNowPlaying()
  private let coordinator: CarPlayCoordinator

  init() {
    coordinator = CarPlayCoordinator(
      environment: world.environment, interface: interface, nowPlaying: nowPlaying)
  }

  // MARK: - Asking

  @Test func aBookWhoseOfferRefusesStartsAsToday() async throws {
    let offer = FakeCarPlayListenOffer()
    offer.asks = false
    world.offers["a"] = offer
    let counter = try connectAndTap("Book a")

    await waitUntil("tap answered") { counter.count == 1 }
    #expect(offer.decisions == 1)
    #expect(world.performed == [.play(try Self.book("a"))])
    #expect(interface.top === nowPlaying.template)
    #expect(interface.alerts.isEmpty)
  }

  @Test func aBookThatAsksAnswersTheCarAndAsksWithJumpAndResume() async throws {
    world.offers["a"] = FakeCarPlayListenOffer(gap: 20 * 60)
    let counter = try connectAndTap("Book a")

    await waitUntil("asked") { interface.presented != nil }
    #expect(counter.count == 1)
    #expect(world.performed.isEmpty)
    let alert = try #require(interface.presented)
    #expect(alert.titleVariants == CarPlayListenOfferCopy.askTitles(gap: 20 * 60))
    #expect(alert.titleVariants.count == 2)
    #expect(alert.actions.map(\.title) == [CarPlayListenOfferCopy.jump, CarPlayListenOfferCopy.resume])
    #expect(alert.actions.map(\.style) == [.default, .cancel])
  }

  @Test func aDoubleTapAsksOnce() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    world.snapshots[.continueListening] = [CarPlayTestWorld.book("a")]
    coordinator.connect()
    let counter = CarPlayCompletionCounter()
    let row = try tab(.continueListening).item("Book a")

    counter.tap(row)
    counter.tap(row)
    await waitUntil("both taps answered") { counter.count == 2 }
    await waitUntil("asked") { interface.presented != nil }
    #expect(offer.decisions == 1)
    #expect(interface.alerts.count == 1)
    #expect(interface.droppedAlertCount == 0)
  }

  @Test func resumeStartsTheBookAsAPlainTap() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }

    try answer(CarPlayListenOfferCopy.resume)
    await waitUntil("started") { interface.top === nowPlaying.template }
    #expect(world.performed == [.play(try Self.book("a"))])
    #expect(offer.decisions == 1)
    #expect(offer.jumps == 0)
    #expect(interface.presented == nil)
  }

  @Test func theResumeRowAsksForTheBookItWouldResume() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    world.resumeBookID = "a"
    let counter = try connectAndTap("Resume")

    await waitUntil("asked") { interface.presented != nil }
    #expect(counter.count == 1)
    try answer(CarPlayListenOfferCopy.resume)
    await waitUntil("started") { world.performed == [.resumeLastPlayed] }
  }

  @Test func aChapterRowAPodcastRowAndAPlayingBookNeverAsk() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    world.offers["b"] = offer
    world.offers["show"] = offer
    world.intendedItemIDs = ["b"]
    let chapter = ListeningQueueRowChapter(
      rowID: 1, chapter: ListeningQueueChapter(start: 0, end: 10, title: "One"))
    world.snapshots[.continueListening] = [
      CarPlayBrowseRow(
        id: "chapter", identity: ListeningIdentity.audiobook(itemID: "a"), title: "Chapter",
        subtitle: nil, artwork: .none, chapter: chapter),
      CarPlayTestWorld.book("b"),
      CarPlayTestWorld.episode("e"),
    ]
    coordinator.connect()
    let list = try tab(.continueListening)
    let counter = CarPlayCompletionCounter()

    for title in ["Chapter", "Book b", "Episode e"] {
      let before = counter.count
      counter.tap(list.item(title))
      await waitUntil("\(title) answered") { counter.count == before + 1 }
    }
    #expect(world.performed.count == 3)
    #expect(offer.decisions == 0)
    #expect(interface.alerts.isEmpty)
  }

  // MARK: - Finding

  @Test func jumpFindsThePageAndAFoundPlacePlaysWithNowPlaying() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }

    try answer(CarPlayListenOfferCopy.jump)
    #expect(offer.jumps == 1)
    let finding = try #require(interface.presented)
    #expect(finding.titleVariants == CarPlayListenOfferCopy.finding)
    #expect(finding.actions.map(\.title) == [CarPlayListenOfferCopy.resume])

    offer.status = nil
    await waitUntil("now playing") { interface.top === nowPlaying.template }
    #expect(interface.presented == nil)
    #expect(world.performed.isEmpty)
    #expect(interface.droppedAlertCount == 0)
  }

  @Test func notFoundResumesAndSaysSo() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }
    try answer(CarPlayListenOfferCopy.jump)

    offer.status = .notFound
    let book = try Self.book("a")
    await waitUntil("resumed") { world.performed == [.play(book)] }
    await waitUntil("said so") {
      interface.presented?.titleVariants == CarPlayListenOfferCopy.notFound
    }
    #expect(offer.decisions == 1)
  }

  @Test func alreadyPastResumesFromTheAudioAndSaysSo() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }
    try answer(CarPlayListenOfferCopy.jump)

    offer.status = .alreadyPast
    await waitUntil("said so") {
      interface.presented?.titleVariants == CarPlayListenOfferCopy.alreadyPast
    }
    #expect(offer.resumes == 1)
    #expect(interface.top === nowPlaying.template)
    #expect(world.performed.isEmpty)
  }

  @Test func theDeadlineCancelsTheFindAndResumes() async throws {
    coordinator.findDeadline = .milliseconds(20)
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }
    try answer(CarPlayListenOfferCopy.jump)

    let book = try Self.book("a")
    await waitUntil("resumed") { world.performed == [.play(book)] }
    #expect(offer.cancels >= 1)
    #expect(interface.presented?.titleVariants == CarPlayListenOfferCopy.notFound)
  }

  @Test func resumeWhileFindingCancelsTheFindAndStarts() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }
    try answer(CarPlayListenOfferCopy.jump)

    try answer(CarPlayListenOfferCopy.resume)
    await waitUntil("started") { interface.top === nowPlaying.template }
    #expect(offer.cancels >= 1)
    #expect(offer.status == nil)
    #expect(world.performed == [.play(try Self.book("a"))])
  }

  // MARK: - Ending

  @Test func aReplacedGraphEndsTheFindAndPlaysNothing() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }
    try answer(CarPlayListenOfferCopy.jump)

    world.generation += 1
    await waitUntil("find cancelled") { offer.cancels >= 1 }
    #expect(interface.presented == nil)
    offer.status = nil
    await awaitQuiescence("nothing shown") { "\(interface.pushed.count)|\(interface.alerts.count)" }
    #expect(world.performed.isEmpty)
    #expect(interface.top !== nowPlaying.template)
  }

  @Test func disconnectingCancelsAnUnansweredAsk() async throws {
    let offer = FakeCarPlayListenOffer()
    world.offers["a"] = offer
    _ = try connectAndTap("Book a")
    await waitUntil("asked") { interface.presented != nil }

    coordinator.disconnect()
    #expect(offer.cancels == 1)
    #expect(interface.presented == nil)
    #expect(world.performed.isEmpty)
  }

  // MARK: - Fixtures

  private func tab(_ tab: CarPlayTab) throws -> CPListTemplate {
    let bar = try #require(interface.root as? CPTabBarTemplate)
    let index = try #require(CarPlayTab.allCases.firstIndex(of: tab))
    return try #require(bar.templates[index] as? CPListTemplate)
  }

  /// Connects with book `a` in Continue Listening and taps the row titled `title`.
  private func connectAndTap(_ title: String) throws -> CarPlayCompletionCounter {
    world.snapshots[.continueListening] = [CarPlayTestWorld.book("a")]
    coordinator.connect()
    let counter = CarPlayCompletionCounter()
    counter.tap(try tab(.continueListening).item(title))
    return counter
  }

  /// Taps `title` on the alert on screen.
  private func answer(_ title: String) throws {
    let alert = try #require(interface.presented)
    let action = try #require(alert.actions.first { $0.title == title })
    action.handler(action)
  }

  private static func book(_ id: String) throws -> ListeningIdentity {
    try #require(ListeningIdentity.audiobook(itemID: id))
  }
}
