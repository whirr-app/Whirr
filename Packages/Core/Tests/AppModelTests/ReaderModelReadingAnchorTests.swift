import Foundation
import ReaderCore
import TestSupport
import Testing

@testable import AppModel

extension ReaderModelTests {
  @Test func immediateAnchorBeatsLongTimeout() async {
    let dropped = await withTaskGroup(of: Int.self) { group in
      for _ in 0..<16 {
        group.addTask {
          var lost = 0
          for _ in 0..<1000 {
            let result = await BoundedWait.value(within: .seconds(60)) { 42 }
            if result != 42 { lost += 1 }
          }
          return lost
        }
      }
      var total = 0
      for await lost in group { total += lost }
      return total
    }
    #expect(dropped == 0)
  }

  // MARK: - Reading anchor

  @Test("each persisted position writes its own anchor after it")
  func persistedPositionWritesItsAnchor() async throws {
    let stateReading = TestReaderStateReading()
    let progress = TestReaderProgressAccess()
    let renderer = FakeEPUBRendering()
    let model = makeModel(stateReading: stateReading, progress: progress, renderer: renderer)
    await open(model, stateReading: stateReading)
    let reported = position(total: 0.2, href: "chapter-1")
    let anchor = try #require(
      ReadingAnchor(
        position: reported, href: "chapter-1", cssSelector: "#p12", cfi: "epubcfi(/6/4!/4/24)"))
    renderer.readingAnchors = [anchor]
    renderer.emit(reported)
    await waitUntil { model.currentPosition == reported }

    await model.close()

    #expect(await progress.writtenAnchors == [anchor])
    #expect(await progress.writtenEbookLocations == ["epubcfi(/6/4!/4/24)"])
    #expect(await progress.events.prefix(2) == ["write", "anchor"])
  }

  @Test("an anchor taken for another position is never written for this one")
  func anchorForAnotherPositionIsNotWritten() async throws {
    let stateReading = TestReaderStateReading()
    let progress = TestReaderProgressAccess()
    let renderer = FakeEPUBRendering()
    let model = makeModel(stateReading: stateReading, progress: progress, renderer: renderer)
    await open(model, stateReading: stateReading)
    let earlier = position(total: 0.1, href: "chapter-1")
    renderer.readingAnchors = [
      try #require(
        ReadingAnchor(
          position: earlier, href: "chapter-1", cssSelector: "#p1", cfi: "epubcfi(/6/4!/4/2)"))
    ]
    let reported = position(total: 0.2, href: "chapter-1")
    renderer.emit(reported)
    await waitUntil { model.currentPosition == reported }

    await model.close()

    #expect(await progress.writtenPositions == [reported])
    #expect(await progress.writtenEbookLocations == [nil], "never an older block's CFI")
    #expect(await progress.writtenAnchors.isEmpty)
  }

  @Test("a position waits for its pending anchor, but only up to the bound")
  func emitterWaitsForTheAnchorWithinItsBound() async throws {
    let progress = TestReaderProgressAccess()
    let renderer = FakeEPUBRendering()
    let reported = position(total: 0.3, href: "chapter-2")
    renderer.readingAnchors = [
      try #require(
        ReadingAnchor(
          position: reported, href: "chapter-2", cssSelector: "#p3", cfi: "epubcfi(/6/6!/4/6)"))
    ]
    renderer.readingAnchorDelay = .milliseconds(20)
    // The fake renderer answers on the main actor, which a loaded parallel run can starve for
    // seconds, so the patient bound is far past any starvation and the late anchor never returns.
    let patient = ReaderIntentEmitter(
      itemID: "item", progress: progress, renderer: renderer, anchorWait: .seconds(60))
    try await patient.emit(ReadingSyncIntent(position: reported))
    #expect(await progress.writtenEbookLocations == ["epubcfi(/6/6!/4/6)"])

    renderer.readingAnchorDelay = .seconds(3_600)
    let bounded = ReaderIntentEmitter(
      itemID: "item", progress: progress, renderer: renderer, anchorWait: .milliseconds(20))
    let started = ContinuousClock.now
    try await bounded.emit(ReadingSyncIntent(position: reported))
    #expect(ContinuousClock.now - started < .seconds(60), "returned on the bound, not the anchor")
    #expect(await progress.writtenEbookLocations == ["epubcfi(/6/6!/4/6)", nil])
    #expect(await progress.writtenAnchors.count == 1, "a late anchor is not written either")
  }

  @Test("a reading anchor round-trips through JSON and refuses an oversized selector")
  func readingAnchorCodingAndBounds() throws {
    let saved = position(total: 0.4, href: "chapter-3")
    let anchor = try #require(
      ReadingAnchor(position: saved, href: "chapter-3", cssSelector: "body > p:nth-child(4)"))
    let decoded = try JSONDecoder().decode(
      ReadingAnchor.self, from: JSONEncoder().encode(anchor))
    #expect(decoded == anchor)
    #expect(
      ReadingAnchor(
        position: saved, href: "chapter-3",
        cssSelector: String(repeating: "a", count: ReadingPosition.maximumStringBytes + 1)) == nil)
    #expect(ReadingAnchor(position: saved, href: "chapter-3", cssSelector: "") == nil)
  }

  @Test("an anchor stored before the CFI existed still decodes, and a bad CFI is dropped")
  func readingAnchorCFICodingAndBounds() throws {
    let saved = position(total: 0.4, href: "chapter-3")
    let withCFI = try #require(
      ReadingAnchor(
        position: saved, href: "chapter-3", cssSelector: "#p4", cfi: "epubcfi(/6/8!/4/8)"))
    let decoded = try JSONDecoder().decode(
      ReadingAnchor.self, from: JSONEncoder().encode(withCFI))
    #expect(decoded.cfi == "epubcfi(/6/8!/4/8)")

    var object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(withCFI)) as? [String: Any])
    object["cfi"] = nil
    let stored = try JSONDecoder().decode(
      ReadingAnchor.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(stored.cfi == nil)
    #expect(stored.cssSelector == "#p4")

    let long = "epubcfi(/6/8!" + String(repeating: "/4", count: 130) + ")"
    #expect(ReadingAnchor(position: saved, href: "chapter-3", cssSelector: "#p4", cfi: long)?.cfi == nil)
    #expect(ReadingAnchor(position: saved, href: "chapter-3", cssSelector: "#p4", cfi: "/4/2")?.cfi == nil)
  }
}
