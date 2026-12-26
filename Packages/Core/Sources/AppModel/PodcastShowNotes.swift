import Foundation

/// Show notes split into the episode's own words and the publisher boilerplate around them:
/// membership plugs, sponsor reads, socials, credits, ad-choices notices. The card draws `primary`
/// and folds `supplementary` behind a disclosure; nothing is discarded.
///
/// Explicit headings and editorial cues take priority over repeated wording. A divider after
/// episode content starts the footer, which can still contain resources or chapter markers.
/// Without a heading, use sponsor wording, recurring paragraphs and neighbouring credits.
/// All classification uses plain text; the attributed paragraphs keep their original links.
///
/// If folding would leave nothing up front, nothing folds.
public struct PodcastShowNotes: Sendable, Equatable {
  /// The notes to show up front, with any feed links (`FeedHTML.attributedParagraphs`). Empty only
  /// when the input held nothing but divider lines.
  public let primaryText: AttributedString
  /// The folded remainder, or `nil` when nothing folded.
  public let supplementaryText: AttributedString?

  /// `primaryText` as plain text.
  public var primary: String { String(primaryText.characters) }
  /// `supplementaryText` as plain text.
  public var supplementary: String? { supplementaryText.map { String($0.characters) } }

  public init(_ notes: String, boilerplate: ShowNotesBoilerplate = .none) {
    self.init(AttributedString(notes), boilerplate: boilerplate)
  }

  private enum Section {
    case body, resources, sponsors, credits, contact

    static func heading(_ lower: String) -> Section? {
      guard lower.count <= 60 else { return nil }
      let label = lower.trimmingCharacters(in: CharacterSet(charactersIn: " :-"))
      switch label {
      case "episode links", "guest links", "guest resources", "episode citations",
        "sources", "references", "further reading", "resources", "featured episodes",
        "featured terms", "related episodes", "chapters", "timestamps", "outline",
        "episode outline", "transcript", "show notes":
        return .resources
      case "sponsored by", "sponsors", "our sponsors", "sponsor details":
        return .sponsors
      case "credits", "episode credits": return .credits
      case "podcast links", "podcast info", "social links", "social media", "support & connect",
        "contact us", "get in touch":
        return .contact
      default:
        if lower.wholeMatch(of: /contact [\p{L} ]{1,30}:/) != nil { return .contact }
        return nil
      }
    }
  }

  /// Editorial entries also bypass the later credit and link-list heuristics.
  private enum Decision { case editorial, ordinary, fold }

  private struct Entry {
    let text: AttributedString
    var decision: Decision
    var folds: Bool { decision == .fold }
    mutating func foldIfOrdinary() {
      if decision == .ordinary { decision = .fold }
    }
  }

  private struct Classifier {
    let boilerplate: ShowNotesBoilerplate
    var section = Section.body
    var inFooter = false

    mutating func classify(_ paragraph: AttributedString) -> Decision {
      let text = String(paragraph.characters)
      let lower = text.lowercased().trimmingCharacters(in: padding)
      if let heading = Section.heading(lower) {
        section = heading
        return heading == .resources ? .editorial : .fold
      }
      if isEditorial(lower) {
        if section != .resources { section = .body }
        return .editorial
      }
      if section == .credits {
        if creditOpenings.contains(where: lower.hasPrefix) { return .fold }
        section = .body
      }
      if section == .sponsors || section == .contact {
        if isListItem(lower) || isAdvertising(text, inReferences: false) { return .fold }
        // A sponsor can be listed by name alone. Avoid extending the block into prose.
        if section == .sponsors, text.wholeMatch(of: /[\p{Lu}][\p{L}\d]{1,24}(?: [\p{Lu}][\p{L}\d]{1,24})?/) != nil {
          return .fold
        }
        section = .body
      }
      if isProductionCredit(lower) || isAdvertising(text, inReferences: section == .resources) {
        section = .body
        return .fold
      }
      if inFooter && lower.contains(/\b(?:thread|documentary|paper|study|article|references?)\b.*\bhere:/),
        lower.contains(linkWithPath) || paragraph.runs.contains(where: { $0.link != nil })
      {
        section = .resources
      }
      if section == .resources {
        if isPromotion(lower) {
          section = .body
          return .fold
        }
        if !isListBoundary(lower) { return .editorial }
        section = .body
      }
      if inFooter { return .fold }
      // A short recurring label may introduce different material each week.
      // Leave known link-list labels to the neighbour pass below.
      if lower.count <= 50 && (lower.hasSuffix(":") || lower.hasSuffix(" -")) {
        return .ordinary
      }
      let introduction = lower.contains("as they answer") || lower.contains("joined by ")
      return boilerplate.contains(paragraph: text, exact: introduction) ? .fold : .ordinary
    }
  }

  private static let padding = CharacterSet.whitespacesAndNewlines.union(
    CharacterSet(charactersIn: "\u{2060}\u{feff}\u{200b}"))

  private static func isEditorial(_ lower: String) -> Bool {
    // A membership pitch can be the only place a full-episode guest is named.
    lower.contains(
      /\b(?:full|whole) (?:episode|interview),? (?:which )?(?:includes? (?:an? )?(?:interview|conversation) with|featuring)\b/
    )
      || lower.hasPrefix("previously on ")
      || lower.contains(/^[\[(]?\d{1,3}:\d{2}(?::\d{2})?[\])]?(\s|$)/)
      || lower.contains(
        /^(?:corrections?|clarification|content warning|trigger warning|warning|update|note|transcript|guest|source|chapter \d+|part \d+):/
      )
      || lower.contains(/^(?:this is )?(?:episode|part|chapter) (?:\d+|[a-z]+) of\b/)
      || lower.contains(
        /^(?:read |find out more about ).*\b(?:report|study|research|briefing|paper|article|investigation)\b/)
  }

  private static func isListItem(_ lower: String) -> Bool {
    lower.contains(/^(?:[-–•] |(?:go to |visit )?https?:\/\/|[^:.!?\n]{1,55}:\s|become a member |members like you!)/)
      || lower.hasPrefix("to support this podcast")
  }

  private static func isListBoundary(_ lower: String) -> Bool {
    ["read:", "follow:", "support:", "merch:", "live show:", "newsletters:"].contains(lower)
      || lower.hasPrefix("follow ") || lower.hasPrefix("read our ")
      || lower.hasPrefix("support: ") || lower.hasPrefix("listen free: ")
  }

  private static func isPromotion(_ lower: String) -> Bool {
    lower.contains(
      /^(?:sign ?up for our newsletter|subscribe to our newsletter|our newsletter comes out|follow our show|leadership support for |hosted by |support public media |become a member |join our newsletter)/
    )
      || lower.contains("is supported by listeners")
      || lower.contains("for our newsletter")
  }

  /// Every rule reads a paragraph's plain text; the attributes, such as links, ride along with
  /// whichever side the paragraph lands on.
  public init(_ notes: AttributedString, boilerplate: ShowNotesBoilerplate = .none) {
    var classifier = Classifier(boilerplate: boilerplate)
    func isDivider(_ line: AttributedString) -> Bool {
      Self.isDivider(String(line.characters))
    }

    var entries: [Entry] = []
    var hasEpisodeText = false

    for paragraph in Self.components(of: notes, separatedBy: "\n\n") {
      let lines = Self.components(of: Self.expandInlineDividers(paragraph), separatedBy: "\n")
      let sections = lines.split(omittingEmptySubsequences: false, whereSeparator: isDivider)
      for (index, section) in sections.enumerated() {
        if index > 0 {
          classifier.section = .body
          classifier.inFooter = hasEpisodeText
        }
        // Some feeds use line breaks for the whole list, including the heading.
        let hasHeading =
          section.count > 1
          && section.contains {
            Section.heading(String($0.characters).lowercased().trimmingCharacters(in: Self.padding)) != nil
          }
        let blocks = hasHeading ? Array(section) : [Self.joined(section, separator: "\n")]
        for text in blocks where !text.characters.isEmpty {
          let decision = classifier.classify(text)
          entries.append(Entry(text: text, decision: decision))
          if decision != .fold { hasEpisodeText = true }
        }
      }
    }

    Self.foldListItems(&entries)
    let ruled = entries.map(\.folds)
    for index in entries.indices.dropFirst().dropLast()
    where ruled[index] == false && ruled[index - 1] && ruled[index + 1]
      && Self.isCreditLine(String(entries[index].text.characters))
    {
      entries[index].foldIfOrdinary()
    }
    let kept = entries.filter { $0.folds == false }.map(\.text)
    let folded = entries.filter(\.folds).map(\.text)
    if kept.isEmpty || folded.isEmpty {
      primaryText = Self.joined(entries.map(\.text), separator: "\n\n")
      supplementaryText = nil
    } else {
      primaryText = Self.joined(kept, separator: "\n\n")
      supplementaryText = Self.joined(folded, separator: "\n\n")
    }
  }

  /// `String.components(separatedBy:)` for attributed text: empty pieces are kept.
  static func components(of text: AttributedString, separatedBy separator: String)
    -> [AttributedString]
  {
    var pieces: [AttributedString] = []
    var start = text.startIndex
    while let match = text.characters[start...].firstRange(of: separator) {
      pieces.append(AttributedString(text[start..<match.lowerBound]))
      start = match.upperBound
    }
    pieces.append(AttributedString(text[start...]))
    return pieces
  }

  static func joined(_ pieces: some Sequence<AttributedString>, separator: String)
    -> AttributedString
  {
    var result = AttributedString()
    for (index, piece) in pieces.enumerated() {
      if index > 0 { result += AttributedString(separator) }
      result += piece
    }
    return result
  }

  /// Some feeds flatten even the divider lines into prose. Require a long, isolated
  /// rule here so punctuation and hyphens in URLs stay untouched.
  private static func expandInlineDividers(_ paragraph: AttributedString) -> AttributedString {
    guard
      paragraph.characters.firstRange(of: "--------") != nil
        || paragraph.characters.firstRange(of: "________") != nil
    else { return paragraph }
    var remaining = paragraph[paragraph.startIndex...]
    var result = AttributedString()
    while let range = remaining.range(of: " (?:-{8,}|_{8,}) ", options: .regularExpression) {
      result += remaining[..<range.lowerBound]
      result += AttributedString("\n---\n")
      remaining = remaining[range.upperBound...]
    }
    result += remaining
    return result
  }

  /// Three or more rule characters and nothing else but spaces. Two dashes are an em-dash stand-in
  /// and three dots an ellipsis, so neither counts.
  static func isDivider(_ line: String) -> Bool {
    let marks = line.filter { $0.isWhitespace == false }
    return marks.count >= 3 && marks.allSatisfy(dividerCharacters.contains)
  }

  private static let dividerCharacters: Set<Character> = [
    "_", "-", "–", "—", "=", "*", "~", "•", "·",
  ]

  private static func isAdvertising(_ paragraph: String, inReferences: Bool) -> Bool {
    // Megaphone pads text with invisible word joiners, which would defeat a prefix match.
    let folded = String(paragraph.drop { $0.isLetter == false && $0.isNumber == false })
      .lowercased()
    return adOpenings.contains { folded.hasPrefix($0) }
      || adMarkers.contains { folded.contains($0) }
      || paragraph.contains(discountCode)
      || isAudienceAppeal(folded)
      // A call to action with a URL is weak evidence inside a list of sources.
      || (!inReferences && isSponsorPlug(folded))
  }

  /// "use code EMPIRE", "use the code 'TRIPUS'", "with code SUMMER26": the code itself must be
  /// written in capitals or digits, which is what separates it from prose about code.
  private static var discountCode: Regex<Substring> {
    /(?i:\b(?:use|with)\s+(?:the\s+)?code)\s+['"‘’“”]?[A-Z0-9]{3,}\b/
  }

  private static func isAudienceAppeal(_ folded: String) -> Bool {
    guard folded.count <= maximumPlugLength else { return false }
    if folded.hasPrefix("to hear ") && folded.contains("sign up") { return true }
    if folded.wholeMatch(of: /follow us[.!:]?/) != nil { return true }
    if folded.contains("audience survey") || folded.contains("listener survey") {
      return folded.contains("tell us how") || folded.contains(surveyInvitation)
    }
    return folded.hasPrefix("for more information") && folded.contains("how you can support")
      && folded.contains(linkWithPath)
  }

  private static var surveyInvitation: Regex<Substring> {
    /\b(?:take|complete|fill (?:in|out)) (?:our|this|the) (?:short |quick )?(?:audience|listener) survey\b/
  }

  private static func isSponsorPlug(_ folded: String) -> Bool {
    folded.count <= maximumPlugLength
      && plugOpenings.contains { folded.hasPrefix($0) }
      && folded.contains(linkWithPath)
  }

  /// A host-read plug is a sentence or two; a body paragraph that opens "Visit…" runs longer.
  private static let maximumPlugLength = 240
  private static let plugOpenings = [
    "try ", "visit ", "go to ", "head to ", "get ", "sign up ", "download ", "check out ", "shop ",
  ]
  /// `example.com/show` with or without a scheme. A bare domain does not count: shows link their
  /// own sites from episode text, and sponsor plugs carry a per-show path to attribute the sale.
  private static var linkWithPath: Regex<Substring> {
    /(?:https?:\/\/)?(?:[a-z0-9-]+\.)+[a-z]{2,}\/[^\s\/)]+/
  }

  /// A heading alone isn't enough to hide arbitrary text following it.
  private static let creditOpenings = [
    "reported by ", "produced by ", "hosted by ", "edited by ", "and edited by ",
    "update reported by ", "update produced by ", "fact-checking by ", "with help from ",
    "with production help from ", "with mixing ", "and mixing ", "original music ",
    "original vocals ", "sound design contributed by ", "liveshow production support ",
  ]

  private static func isProductionCredit(_ lower: String) -> Bool {
    if lower.count <= 120,
      lower.contains(/^(?:(?:assistant |executive |senior |video |social )producer|video editor):\s/)
    {
      return true
    }
    return lower.prefix(150).contains(
      #/
        ^(?:
          (?:this|today['’]s|our\ original)\ (?:episode|show|update)
          |these\ episodes
          |the\ original\ [^.!?\n]{1,40}\ episodes
        )
        (?:\ of\ [^.!?\n]{1,60})?\ (?:was|is|were)\ (?:hosted|produced|reported(?:\ and\ produced)?)\ by\s
      /#)
  }

  private static func foldListItems(_ entries: inout [Entry]) {
    let labels = entries.map { String($0.text.characters.prefix(60)).lowercased() }
    for index in labels.indices {
      let label = labels[index]
      if label.hasPrefix("music: "), index > 0,
        isProductionCredit(String(entries[index - 1].text.characters).lowercased())
      {
        entries[index].foldIfOrdinary()
      }
      guard index + 1 < labels.count else { break }
      if label.wholeMatch(of: /read(?: [^:\n]{1,40})?:/) != nil && entries[index + 1].folds {
        entries[index].foldIfOrdinary()
      }
      let next = labels[index + 1]
      // A producer heading can start a run of credits without a divider.
      if label.hasPrefix("producer: "), entries[index + 1].folds, isProductionCredit(next) {
        entries[index].foldIfOrdinary()
      }
      if (label == "merch:" && next.hasSuffix(" shop"))
        || (label == "support:" && (next.hasSuffix("+") || next.contains("sponsor-free")))
      {
        entries[index].foldIfOrdinary()
        entries[index + 1].foldIfOrdinary()
      }
      guard label.wholeMatch(of: /follow(?: [^:\n]{1,40})?:/) != nil else { continue }
      var end = index + 1
      while end < labels.count,
        labels[end].wholeMatch(of: /(?:[-•—–] )?(?:instagram|tiktok|youtube|facebook|twitter|bluesky|threads)/) != nil
      {
        end += 1
      }
      if end > index + 1 {
        for item in index..<end { entries[item].foldIfOrdinary() }
      }
    }
  }

  /// One short line shaped `Label: name` or `Label - name`, with a label of at most four words.
  static func isCreditLine(_ paragraph: String) -> Bool {
    guard paragraph.count <= 80, paragraph.contains("\n") == false,
      let separator = paragraph.firstRange(of: ": ") ?? paragraph.firstRange(of: " - ")
    else { return false }
    let label = paragraph[..<separator.lowerBound].split(separator: " ")
    let name = paragraph[separator.upperBound...]
    guard let first = label.first?.lowercased(),
      !["correction", "update", "note", "warning", "chapter", "part", "source"].contains(first)
    else { return false }
    return (1...4).contains(label.count) && name.contains { $0.isLetter }
  }

  private static let adOpenings = [
    "sponsored by", "this episode is sponsored", "this episode is brought to you",
    "today's episode is brought to you", "today’s episode is brought to you",
    "thanks to our sponsor", "support for this show", "support for this podcast",
    "brought to you by",
  ]

  private static let adMarkers = [
    "ad choices", "adchoices", "podcastchoices.com", "acast.com/privacy", "promo code",
    "discount code",
  ]
}
