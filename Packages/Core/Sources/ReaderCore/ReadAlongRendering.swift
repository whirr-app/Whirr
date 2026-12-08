import Foundation

/// One sentence of a text element, as the renderer's sentence tokenizer splits it.
/// The id is `"<elementID>.s<n>"`, valid until the publication closes. The text is
/// user content: held in memory only, never logged or kept (SECURITY.md rule 20).
public struct BookTextSentence: Sendable, Equatable {
  public let id: String
  public let text: String

  public init(id: String, text: String) {
    self.id = id
    self.text = text
  }
}

/// Where a read-along target lies against the page on screen.
public enum ReadAlongTargetVisibility: Sendable, Equatable {
  case onScreen
  /// The target starts on this page and runs on past it. `shown` is the share of it on this
  /// page, 0 to 1, so the page can turn when the voice reaches the rest.
  case runsOn(shown: Double)
  /// Off screen, or it cannot be told, so the caller moves.
  case offScreen
}

/// What read-along needs from the page. Separate from `EPUBRendering`, so
/// a renderer that cannot follow the audio simply does not conform and the action is not offered.
///
/// A *target* is what the highlight covers: a sentence id from `sentences(inTextElement:)`, or an
/// element id from the latest `textElements()` when the sentence counts disagree and the reader
/// falls back to the paragraph.
@MainActor
public protocol ReadAlongRendering: AnyObject {
  /// The sentences of an element from the latest `textElements()`, in order, each keeping its
  /// locator in the renderer. Empty when the id is unknown or the element cannot be tokenised.
  func sentences(inTextElement id: String) async -> [BookTextSentence]

  /// Draws the read-along highlight on one target, or clears it when `id` is nil. Independent of
  /// the search and pick-up highlights. A change of resource clears the old copy first.
  func highlightReadAlong(id: String?) async

  /// Where the target's text lies against the viewport. A target that starts off screen but
  /// shows part of itself counts as on screen.
  func readAlongTargetVisibility(id: String) async -> ReadAlongTargetVisibility

  /// Turns one page forward, bracketed like `go(toReadAlongTarget:)`, for a target that runs on
  /// past the page. Returns false when the page could not turn.
  func turnReadAlongPage() async -> Bool

  /// Moves the page to the target without a return point. The move is bracketed, so it is never
  /// reported on `readAlongUserMoves`. Returns false when the target is unknown or the move
  /// failed.
  func go(toReadAlongTarget id: String) async -> Bool

  /// A value each time the page moves by something other than Whirr's own bracketed moves: an
  /// in-text link, a drag, any move the reader model does not see. A new call replaces the
  /// previous stream, which finishes.
  func readAlongUserMoves() -> AsyncStream<Void>
}
