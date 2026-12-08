import Foundation
import ReaderCore
import Testing

@testable import Whirr

/// The listen offer's headless text read. Opening a real publication
/// needs a fixture EPUB, which this target does not carry; the walk itself is the renderer's
/// (`ReadiumEPUBRenderer.walkTextElements(of:)`) and is covered there.
@MainActor
@Suite struct ReadiumBookTextExtractorTests {
  @Test func aMissingFileIsNoEbook() async {
    let missing = FileManager.default.temporaryDirectory
      .appendingPathComponent("listen-offer-\(UUID().uuidString).epub")

    await #expect(throws: EPUBRenderingOpenFailure.noEbook) {
      _ = try await ReadiumBookTextExtractor().textContents(
        localFileURL: missing, normalizing: "OEBPS/chapter1.xhtml", place: nil, locating: nil)
    }
  }

  /// The Content API starts at a resource's first element when the anchor's selector selects
  /// nothing or names a block it does not treat as one, so that element proves nothing on its
  /// own. It is the anchor only when reading stopped on the resource's first page.
  @Test func theResourcesFirstElementIsTrustedOnlyOnItsFirstPage() {
    #expect(
      ReadiumBookTextExtractor.verifiedAnchorElementID(
        "t40", firstInResource: "t40", savedProgression: 0.4) == nil)
    #expect(
      ReadiumBookTextExtractor.verifiedAnchorElementID(
        "t40", firstInResource: "t40", savedProgression: 0) == "t40")
    #expect(
      ReadiumBookTextExtractor.verifiedAnchorElementID(
        "t52", firstInResource: "t40", savedProgression: 0.4) == "t52")
    #expect(
      ReadiumBookTextExtractor.verifiedAnchorElementID(
        nil, firstInResource: "t40", savedProgression: 0.4) == nil)
  }

  @Test func aFileThatIsNotAnEPUBIsRefused() async throws {
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("listen-offer-\(UUID().uuidString).epub")
    try Data("not a book".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }

    await #expect(throws: EPUBRenderingOpenFailure.self) {
      _ = try await ReadiumBookTextExtractor().textContents(
        localFileURL: file, normalizing: nil, place: nil, locating: nil)
    }
  }
}
