import Foundation
import ReaderCore

/// The pure parts of read-along's renderer side, kept apart from
/// Readium so they run in plain unit tests.
nonisolated enum ReadAlongSentenceTable {
  /// A sentence with no letter or digit (a stray quote, an ellipsis, a rule of dashes) is not
  /// spoken, so it gets no id and no highlight.
  static func isReadable(_ text: String) -> Bool {
    text.contains { $0.isLetter || $0.isNumber }
  }

  /// `"<elementID>.s<n>"`, with `n` counting kept sentences from zero so ids stay dense.
  static func sentenceID(element: String, index: Int) -> String {
    "\(element).s\(index)"
  }

  /// The kept sentences of one element, in order, each paired with the locator the tokenizer gave
  /// it. Text is trimmed; it is user content and is not logged.
  static func entries<Place>(
    element: String, segments: [(text: String, locator: Place)]
  ) -> [(sentence: BookTextSentence, locator: Place)] {
    var kept: [(sentence: BookTextSentence, locator: Place)] = []
    for segment in segments {
      let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard isReadable(text) else { continue }
      let id = sentenceID(element: element, index: kept.count)
      kept.append((BookTextSentence(id: id, text: text), segment.locator))
    }
    return kept
  }
}

nonisolated enum ReadAlongTargets {
  /// A sentence id from the sentence store, else an element id from the text-element store (the
  /// paragraph fallback). Nil for anything else.
  static func resolve<Place>(
    _ id: String, sentences: [String: Place], elements: [String: Place]
  ) -> Place? {
    sentences[id] ?? elements[id]
  }

  /// Readium updates a decoration only in the resource of its new locator, so a copy drawn in
  /// another resource stays until the group is cleared.
  static func needsClear(previousHref: String?, newHref: String) -> Bool {
    guard let previousHref else { return false }
    return previousHref != newHref
  }
}

/// Which of Whirr's own moves are in flight, so a `locationDidChange` that arrives inside one is
/// not reported as the reader moving the page. The navigator notifies a location some time after
/// `go` returns (it polls until idle), so a closed bracket keeps absorbing for a grace period.
nonisolated struct ReadAlongMoveBracket: Equatable {
  /// Long enough for a page-turn or restore to report its location, short enough that a reader's
  /// own drag right after is still seen. A move by the reader inside this window is not reported.
  static let moveGrace: TimeInterval = 0.5
  /// A preferences submit or a rotation reflows the page, and the location follows the reflow.
  static let layoutGrace: TimeInterval = 1.0

  private(set) var openCount = 0
  private(set) var heldUntil: Date?

  mutating func open() {
    openCount += 1
  }

  mutating func close(at now: Date, grace: TimeInterval) {
    guard openCount > 0 else { return }
    openCount -= 1
    heldUntil = max(heldUntil ?? .distantPast, now.addingTimeInterval(grace))
  }

  func isOpen(at now: Date) -> Bool {
    if openCount > 0 { return true }
    guard let heldUntil else { return false }
    return now < heldUntil
  }

  mutating func reset() {
    self = ReadAlongMoveBracket()
  }
}

/// The page script behind `readAlongTargetVisibility`. It reads the rectangles of the drawn
/// `readalong` decoration (the DOM range Readium's decorator already located, fuzzy matching
/// included) and tests them against the viewport. Both axes are tested, so it holds for paginated
/// columns, which Readium scrolls horizontally, and for scroll mode. A target whose first line is
/// on screen but whose later lines are not runs on past the page; the share of its line width on
/// screen stands for the share of its words, so the page turns when the voice gets there.
nonisolated enum ReadAlongOnScreenScript {
  enum Outcome: Equatable {
    case visible
    case runsOn(shown: Double)
    case hidden
    /// No decoration is drawn in this document yet.
    case notDrawn
  }

  /// One decoration id per target, so the script can tell the target's highlight from the one
  /// Readium has not yet replaced.
  static func decorationID(for targetID: String) -> String {
    "readalong-\(targetID)"
  }

  /// Measures only the decoration with `decorationID`. Until Readium has drawn it, the page may
  /// still hold the previous target's highlight, and the script answers "none" rather than
  /// measuring that one.
  static func source(decorationID: String) -> String {
    """
    (function () {
      var group = window.readium && readium.getDecorations && readium.getDecorations("readalong");
      var items = group && group.items;
      if (!items || items.length === 0) return "none";
      var width = window.innerWidth, height = window.innerHeight;
      var found = false, total = 0, shown = 0, firstShown = null;
      for (var i = 0; i < items.length; i++) {
        if (items[i].decoration.id !== \(javaScriptString(decorationID))) continue;
        found = true;
        var rects = items[i].range.getClientRects();
        for (var j = 0; j < rects.length; j++) {
          var r = rects[j];
          if (r.width === 0 && r.height === 0) continue;
          var on = r.right > 0 && r.left < width && r.bottom > 0 && r.top < height;
          if (firstShown === null) firstShown = on;
          total += r.width;
          if (on) shown += r.width;
        }
      }
      if (!found) return "none";
      if (shown === 0) return "hidden";
      if (firstShown && shown < total) return "runs:" + (shown / total);
      return "visible";
    })()
    """
  }

  /// A double-quoted JavaScript string literal.
  static func javaScriptString(_ text: String) -> String {
    var quoted = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": quoted += "\\\""
      case "\\": quoted += "\\\\"
      case "\n": quoted += "\\n"
      case "\r": quoted += "\\r"
      case "\u{2028}": quoted += "\\u2028"
      case "\u{2029}": quoted += "\\u2029"
      default: quoted.unicodeScalars.append(scalar)
      }
    }
    return quoted + "\""
  }

  static func outcome(fromScriptResult value: Any) -> Outcome? {
    guard let text = value as? String else { return nil }
    switch text {
    case "visible": return .visible
    case "hidden": return .hidden
    case "none": return .notDrawn
    default:
      guard text.hasPrefix("runs:"), let shown = Double(text.dropFirst(5)), shown.isFinite else {
        return nil
      }
      return .runsOn(shown: min(max(shown, 0), 1))
    }
  }
}
