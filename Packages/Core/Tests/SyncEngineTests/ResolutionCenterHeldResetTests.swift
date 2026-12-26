import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

@Suite("Resolution Center held resets")
struct ResolutionCenterHeldResetTests {
  @Test("a held reset is listed for the user")
  func aHeldResetIsListed() async throws {
    let h = try await ResolutionCenterHarness()
    let operationId = try await h.seedHeldReset(capture: ProgressResetCapture(ebookProgress: 0.4))

    let items = try await h.resolutionCenter.fetchOpenItems()

    #expect(items.map(\.kind) == [.heldReset(operationId: operationId, hasSavedPlace: true)])
  }

  @Test("a held reset with nothing saved offers no place to put back")
  func aHeldResetWithNothingSavedHasNoSavedPlace() async throws {
    let h = try await ResolutionCenterHarness()
    let operationId = try await h.seedHeldReset(capture: ProgressResetCapture())

    let items = try await h.resolutionCenter.fetchOpenItems()

    #expect(items.map(\.kind) == [.heldReset(operationId: operationId, hasSavedPlace: false)])
  }

  @Test("using the server's progress completes the reset locally without any request")
  func usingTheServerCompletesLocally() async throws {
    let h = try await ResolutionCenterHarness()
    let operationId = try await h.seedHeldReset(capture: ProgressResetCapture(ebookProgress: 0.4))

    try await h.resolutionCenter.takeServerAfterReset(operationId: operationId)

    #expect(h.http.requests.isEmpty)
    #expect(try h.fetchOperation(operationId) == nil)
    #expect(try await h.resolutionCenter.fetchOpenItems().isEmpty)
  }

  @Test("putting back the saved place patches only the other format, then completes the reset")
  func puttingBackPatchesTheSavedPlace() async throws {
    let h = try await ResolutionCenterHarness()
    let operationId = try await h.seedHeldReset(
      capture: ProgressResetCapture(ebookProgress: 0.4, ebookLocation: "epubcfi(/6/2)"))
    h.http.enqueue(HTTPResponse(statusCode: 200, headers: [:], body: Data()))

    try await h.resolutionCenter.restoreSavedPlace(operationId: operationId)

    let patch = try #require(h.http.requests.last)
    #expect(patch.method == .patch)
    let object = try #require(JSONSerialization.jsonObject(with: patch.body ?? Data()) as? [String: Any])
    #expect(object["ebookProgress"] as? Double == 0.4)
    #expect(object["currentTime"] == nil)
    #expect(try h.fetchOperation(operationId) == nil)
  }

  @Test("a failed put-back leaves the reset held")
  func aFailedPutBackStaysHeld() async throws {
    let h = try await ResolutionCenterHarness()
    let operationId = try await h.seedHeldReset(capture: ProgressResetCapture(ebookProgress: 0.4))
    h.http.enqueueFailure(FakeHTTPClientError(message: "offline"))

    await #expect(throws: (any Error).self) {
      try await h.resolutionCenter.restoreSavedPlace(operationId: operationId)
    }

    #expect(try h.fetchOperation(operationId)?.state == .needsResolution)
  }
}
