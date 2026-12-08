import DesignSystem
import Foundation
import ReaderCore
import ReadiumNavigator
import ReadiumShared
import UIKit

/// Read-along's side of the renderer: sentences from Readium's own
/// text tokenizer, one decoration for the sentence being read, and the moves it does and does not
/// report. Sentence text and locators are book text: held in memory, never logged or persisted
/// (SECURITY.md rule 20).
extension ReadiumEPUBRenderer: ReadAlongRendering {
  static let readAlongGroup = "readalong"

  // MARK: Sentences

  func sentences(inTextElement id: String) async -> [BookTextSentence] {
    if let cached = sentencesByElement[id] { return cached }
    guard lifecycle.state == .publicationOpen, let publication,
      let stored = textElementLocators[id]
    else { return [] }
    let segments = await Self.sentenceSegments(of: stored, in: publication)
    // A close, a new text walk or a new publication while tokenising drops what was read.
    guard self.publication === publication, textElementLocators[id] == stored else { return [] }
    let entries = ReadAlongSentenceTable.entries(element: id, segments: segments)
    for entry in entries { sentenceLocators[entry.sentence.id] = entry.locator }
    let sentences = entries.map { $0.sentence }
    sentencesByElement[id] = sentences
    return sentences
  }

  /// The element's sentence segments, or none when its content cannot be re-read as the same
  /// block (a different resource or selector would put the highlight on the wrong text).
  private static func sentenceSegments(
    of stored: Locator, in publication: Publication
  ) async -> [(text: String, locator: Locator)] {
    guard let iterator = publication.content(from: stored)?.iterator(),
      let element = try? await iterator.next(),
      isSameBlock(element.locator, stored)
    else { return [] }
    let tokenizer = makeTextContentTokenizer(
      defaultLanguage: publication.metadata.language,
      contextSnippetLength: 50,
      textTokenizerFactory: { makeDefaultTextTokenizer(unit: .sentence, language: $0) }
    )
    guard let text = (try? tokenizer(element))?.first as? TextContentElement else { return [] }
    return text.segments.map { (text: $0.text, locator: $0.locator) }
  }

  private static func isSameBlock(_ found: Locator, _ stored: Locator) -> Bool {
    normalizedResourceHref(found.href.string) == normalizedResourceHref(stored.href.string)
      && found.locations.cssSelector == stored.locations.cssSelector
  }

  // MARK: Highlight

  func highlightReadAlong(id: String?) async {
    readAlongHighlightGeneration &+= 1
    let generation = readAlongHighlightGeneration
    guard let navigator, navigator.supports(decorationStyle: .highlight) else {
      readAlongHighlight = nil
      return
    }
    guard let id, let locator = readAlongLocator(for: id) else {
      readAlongHighlight = nil
      navigator.apply(decorations: [], in: Self.readAlongGroup)
      return
    }
    let href = Self.normalizedResourceHref(locator.href.string)
    if ReadAlongTargets.needsClear(previousHref: readAlongHighlight?.href, newHref: href) {
      navigator.apply(decorations: [], in: Self.readAlongGroup)
      // `apply` cancels a pending apply for the group, so the clear needs a moment to start
      // before the new decoration is applied.
      try? await Task.sleep(for: .milliseconds(50))
      guard generation == readAlongHighlightGeneration, self.navigator === navigator else { return }
    }
    let style = Decoration.Style.highlight(tint: readAlongTint, isActive: false)
    navigator.apply(
      decorations: [
        Decoration(
          id: ReadAlongOnScreenScript.decorationID(for: id), locator: locator, style: style)
      ],
      in: Self.readAlongGroup)
    readAlongHighlight = (id, href)
  }

  /// The reader theme's accent for the theme in force, so the highlight reads on the page.
  var readAlongTint: UIColor {
    let palette = Self.readAlongPalette(for: currentPreferences.theme, systemTheme: systemTheme)
    let accent = palette.accent
    return UIColor(red: accent.red, green: accent.green, blue: accent.blue, alpha: 1)
  }

  static func readAlongPalette(
    for theme: ReaderCore.ReaderTheme, systemTheme: ReadiumNavigator.Theme
  ) -> ReaderThemePalette {
    switch theme {
    case .light: .light
    case .sepia: .sepia
    case .dark: .dark
    case .system: systemTheme == .dark ? .dark : .light
    }
  }

  private func readAlongLocator(for id: String) -> Locator? {
    ReadAlongTargets.resolve(id, sentences: sentenceLocators, elements: textElementLocators)
  }

  // MARK: On screen

  /// Reads the drawn decoration's rectangles on the page, so it covers only the target last
  /// highlighted and only while its resource is the one on screen.
  func readAlongTargetVisibility(id: String) async -> ReadAlongTargetVisibility {
    guard lifecycle.state == .publicationOpen, let navigator,
      let drawn = readAlongHighlight, drawn.id == id,
      let current = navigator.currentLocation,
      Self.normalizedResourceHref(current.href.string) == drawn.href
    else { return .offScreen }
    // The decoration is applied on a task, so it may not be in the page yet; until it is, the
    // script reports it not drawn rather than measuring the previous target's highlight.
    let script = ReadAlongOnScreenScript.source(
      decorationID: ReadAlongOnScreenScript.decorationID(for: id))
    for attempt in 0..<6 {
      if attempt > 0 { try? await Task.sleep(for: .milliseconds(80)) }
      let result = await navigator.evaluateJavaScript(script)
      guard case .success(let value) = result,
        let outcome = ReadAlongOnScreenScript.outcome(fromScriptResult: value)
      else { return .offScreen }
      guard readAlongHighlight?.id == id else { return .offScreen }
      switch outcome {
      case .visible: return .onScreen
      case .runsOn(let shown): return .runsOn(shown: shown)
      case .hidden: return .offScreen
      case .notDrawn: continue
      }
    }
    return .offScreen
  }

  // MARK: Moves

  /// `go(to:)` directly: `jump` sets a return point, which a followed sentence must not.
  func go(toReadAlongTarget id: String) async -> Bool {
    guard lifecycle.state == .publicationOpen, let navigator,
      let locator = readAlongLocator(for: id)
    else { return false }
    openMoveBracket()
    defer { closeMoveBracket() }
    return await navigator.go(to: locator, options: .none)
  }

  func turnReadAlongPage() async -> Bool {
    guard lifecycle.state == .publicationOpen, let navigator else { return false }
    openMoveBracket()
    defer { closeMoveBracket() }
    return await navigator.goForward(options: .none)
  }

  func readAlongUserMoves() -> AsyncStream<Void> {
    userMoveContinuation?.finish()
    let made = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    userMoveContinuation = made.continuation
    return made.stream
  }

  func openMoveBracket() {
    moveBracket.open()
  }

  func closeMoveBracket(grace: TimeInterval = ReadAlongMoveBracket.moveGrace) {
    moveBracket.close(at: Date(), grace: grace)
  }

  func layoutTransition(finished: Bool) {
    if finished {
      closeMoveBracket(grace: ReadAlongMoveBracket.layoutGrace)
    } else {
      openMoveBracket()
    }
  }

  /// While the app is inactive (Control Centre, a notification) the page can report its location
  /// again without moving; those reports are held, and for a layout's grace after return.
  func holdMoveReports(whileInactive inactive: Bool) {
    guard inactive != isHoldingWhileInactive else { return }
    isHoldingWhileInactive = inactive
    if inactive {
      openMoveBracket()
    } else {
      closeMoveBracket(grace: ReadAlongMoveBracket.layoutGrace)
    }
  }

  /// In-text link navigation is deliberately not bracketed, so it arrives here.
  func reportUserMoveIfUnbracketed() {
    guard moveBracket.isOpen(at: Date()) == false else { return }
    userMoveContinuation?.yield()
  }

  func finishReadAlongMoves() {
    userMoveContinuation?.finish()
    userMoveContinuation = nil
    moveBracket.reset()
    isHoldingWhileInactive = false
  }

  // MARK: Clearing

  /// Drops the sentence stores and the highlight with the text elements they came from.
  func clearReadAlong() {
    sentenceLocators.removeAll()
    sentencesByElement.removeAll()
    readAlongHighlightGeneration &+= 1
    readAlongHighlight = nil
    guard let navigator, navigator.supports(decorationStyle: .highlight) else { return }
    navigator.apply(decorations: [], in: Self.readAlongGroup)
  }
}
