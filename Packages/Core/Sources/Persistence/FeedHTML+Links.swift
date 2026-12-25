import Foundation

/// Feed links for the episode card's show notes. Feed text is untrusted: only a plain web or mail
/// destination becomes a link, and the App still confirms each one before leaving (SECURITY 11b).
extension FeedHTML {
  /// `paragraphs` with each feed anchor, and each address or labelled handle written in the text
  /// (`bareLinks`), carried as `.link` over its text. The characters are always exactly `paragraphs(value)`'s, so anything
  /// that folds or matches the plain text reads the same text here.
  public static func attributedParagraphs(_ value: String?) -> AttributedString? {
    guard let laidOut = laidOutParagraphs(value) else { return nil }
    var text = AttributedString(laidOut.text)
    for link in laidOut.links {
      text[scalarRange(link.scalars, in: text)].link = link.url
    }
    var taken = laidOut.links.map(\.scalars)
    for link in bareLinks(in: laidOut.text) + handleLinks(in: laidOut.text)
    where taken.allSatisfy({ $0.overlaps(link.scalars) == false }) {
      text[scalarRange(link.scalars, in: text)].link = link.url
      taken.append(link.scalars)
    }
    return text
  }

  /// The destination an anchor or a bare address may carry: absolute `http` or `https` with a host,
  /// or `mailto`, and never with a user or password, which exist to make a link read as another
  /// site's. Anything else leaves the text unlinked.
  static func linkURL(_ candidate: String) -> URL? {
    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
      url.user == nil, url.password == nil
    else { return nil }
    switch scheme {
    case "http", "https":
      return url.host?.isEmpty == false ? url : nil
    case "mailto":
      return trimmed.count > "mailto:".count ? url : nil
    default:
      return nil
    }
  }

  enum AnchorTag: Equatable {
    case opening(URL?)
    case closing
  }

  /// `tag` is a tag's inside, without its angle brackets. Only `a` counts, not `abbr` or `audio`.
  static func anchorTag(_ tag: String) -> AnchorTag? {
    let isClosing = tag.hasPrefix("/")
    let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }
    guard name.lowercased() == "a" else { return nil }
    if isClosing { return .closing }
    return .opening(hrefValue(in: tag).flatMap { linkURL(decodedHref($0)) })
  }

  /// The `href` attribute's value, double-quoted, single-quoted or bare.
  private static func hrefValue(in tag: String) -> String? {
    guard let match = tag.firstMatch(of: hrefAttribute) else { return nil }
    return String(match.output.1 ?? match.output.2 ?? match.output.3 ?? "")
  }

  private static var hrefAttribute: Regex<(Substring, Substring?, Substring?, Substring?)> {
    /\s(?i:href)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/
  }

  /// Tags are read before entities are decoded, so `&amp;` in a query string arrives encoded.
  private static func decodedHref(_ href: String) -> String {
    decodeEntities(href)
  }

  /// Addresses written into the text, found the way Notes and Messages find them: web addresses
  /// with or without a scheme, and email addresses as `mailto:`. One written without a scheme opens
  /// as `https`. Each still has to pass `linkURL`.
  static func bareLinks(in text: String) -> [(scalars: Range<Int>, url: URL)] {
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    else { return [] }
    let whole = NSRange(text.startIndex..., in: text)
    return detector.matches(in: text, range: whole).compactMap { match in
      guard let found = match.url, let range = Range(match.range, in: text),
        let url = linkURL(upgradedToHTTPS(found, written: text[range]).absoluteString)
      else { return nil }
      return (scalarOffsets(of: range, in: text), url)
    }
  }

  /// `www.example.com` arrives from the detector as `http://`; nothing in the feed asked for that.
  private static func upgradedToHTTPS(_ url: URL, written: Substring) -> URL {
    guard url.scheme?.lowercased() == "http", written.lowercased().hasPrefix("http") == false,
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return url }
    components.scheme = "https"
    return components.url ?? url
  }

  /// `@handles` on a line labelled with one platform, such as `Instagram: @show`. An `@name` in
  /// prose, or under any other label, names nobody we can place, so it stays plain.
  static func handleLinks(in text: String) -> [(scalars: Range<Int>, url: URL)] {
    var links: [(scalars: Range<Int>, url: URL)] = []
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let labelWords = line[..<colon].split { $0.isLetter == false }.map { $0.lowercased() }
      // Every label word must name the platform, so "Episode X: …" is not a handle line.
      let profiles = Set(labelWords.compactMap { profileURLPrefixes[$0] })
      guard profiles.count == 1, labelWords.allSatisfy({ profileURLPrefixes[$0] != nil }),
        let prefix = profiles.first
      else { continue }
      for match in line[colon...].matches(of: handle) {
        var name = match.output.1
        while name.last == "." { name = name.dropLast() }
        guard name.isEmpty == false, let url = URL(string: prefix + name) else { continue }
        let range = line.index(before: name.startIndex)..<name.endIndex
        links.append((scalarOffsets(of: range, in: text), url))
      }
    }
    return links
  }

  private static var handle: Regex<(Substring, Substring)> {
    /(?:^|[^\w@])@([A-Za-z0-9_.]{1,50})/
  }

  /// Where each platform keeps a profile, keyed by the label word that names it.
  private static let profileURLPrefixes: [String: String] = [
    "x": "https://x.com/", "twitter": "https://x.com/",
    "instagram": "https://www.instagram.com/", "insta": "https://www.instagram.com/",
    "tiktok": "https://www.tiktok.com/@", "threads": "https://www.threads.net/@",
    "youtube": "https://www.youtube.com/@", "bluesky": "https://bsky.app/profile/",
    "facebook": "https://www.facebook.com/",
  ]

  private static func scalarOffsets(of range: Range<String.Index>, in text: String) -> Range<Int> {
    let start = text.unicodeScalars.distance(from: text.startIndex, to: range.lowerBound)
    return start..<(start + text.unicodeScalars.distance(from: range.lowerBound, to: range.upperBound))
  }

  private static func scalarRange(_ range: Range<Int>, in text: AttributedString)
    -> Range<AttributedString.Index>
  {
    let start = text.unicodeScalars.index(text.startIndex, offsetBy: range.lowerBound)
    let end = text.unicodeScalars.index(start, offsetBy: range.count)
    return start..<end
  }
}

// MARK: - Paragraph tokens

extension FeedHTML {
  enum ParagraphBreak {
    case space, line, paragraph
  }

  enum ParagraphToken {
    case content(String)
    case separator(ParagraphBreak)
    case linkStart(URL)
    case linkEnd
  }

  /// Joins the tokens with no separator before the first content or after the last, and measures
  /// where each link's text landed. A link is cut at a line or paragraph break, so a break inside
  /// an anchor is never itself a link.
  static func render(_ tokens: [ParagraphToken]) -> LaidOutParagraphs? {
    func isContent(_ token: ParagraphToken) -> Bool {
      if case .content = token { return true }
      return false
    }
    guard let first = tokens.firstIndex(where: isContent),
      let last = tokens.lastIndex(where: isContent)
    else { return nil }

    var result = LaidOutParagraphs(text: "", links: [])
    var scalars = 0
    var link: (url: URL, start: Int?)?

    func endSpan() {
      guard let open = link, let start = open.start else { return }
      if start < scalars { result.links.append((start..<scalars, open.url)) }
      link?.start = nil
    }

    for (index, token) in tokens.enumerated() {
      switch token {
      case .content(let text):
        if link != nil, link?.start == nil { link?.start = scalars }
        result.text += text
        scalars += text.unicodeScalars.count
      case .separator(let kind):
        guard (first..<last).contains(index) else { continue }
        if kind != .space { endSpan() }
        let separator = kind == .paragraph ? "\n\n" : kind == .line ? "\n" : " "
        result.text += separator
        scalars += separator.unicodeScalars.count
      case .linkStart(let url):
        endSpan()
        link = (url, nil)
      case .linkEnd:
        endSpan()
        link = nil
      }
    }
    endSpan()
    return result
  }
}
