import Foundation
import Testing

@testable import Persistence

/// `FeedHTML.attributedParagraphs`: the same text as `paragraphs`, with feed links kept as `.link`.
@Suite struct FeedHTMLLinkTests {
  /// Each linked run's text and destination, in order.
  private func links(_ text: AttributedString?) -> [Link] {
    guard let text else { return [] }
    return text.runs.compactMap { run in
      run.link.map { Link(text: String(text[run.range].characters), url: $0.absoluteString) }
    }
  }

  struct Link: Equatable {
    let text: String
    let url: String
  }

  @Test("an anchor links its text only, not the spaces around it")
  func anchorLinksItsTextOnly() {
    let html = "<p>Visit <a href=\"https://example.com/show\"> our site </a> today.</p>"
    let text = FeedHTML.attributedParagraphs(html)
    #expect(text.map { String($0.characters) } == "Visit our site today.")
    #expect(links(text) == [Link(text: "our site", url: "https://example.com/show")])
  }

  @Test("single-quoted, unquoted and entity-encoded hrefs all resolve")
  func hrefForms() {
    let html =
      "<a class='x' href='https://a.example/1?x=1&amp;y=2'>One</a> "
      + "<a href=https://b.example/2 target=_blank>Two</a> "
      + "<A HREF=\"mailto:hi@example.com\">Three</A>"
    #expect(
      links(FeedHTML.attributedParagraphs(html)) == [
        Link(text: "One", url: "https://a.example/1?x=1&y=2"),
        Link(text: "Two", url: "https://b.example/2"),
        Link(text: "Three", url: "mailto:hi@example.com"),
      ])
  }

  @Test("hrefs that are not plain web or mail links leave the anchor text plain")
  func unsafeHrefsStayPlain() {
    for href in [
      "javascript:alert(1)", "data:text/html,hi", "file:///etc/hosts", "spotify:show:1",
      "/relative/path", "https://user:pass@example.com/", "https://user@example.com/", "https://",
      "",
    ] {
      let text = FeedHTML.attributedParagraphs("<p>Before <a href=\"\(href)\">link</a> after.</p>")
      #expect(text.map { String($0.characters) } == "Before link after.", "\(href)")
      #expect(links(text).isEmpty, "\(href) must not become a link")
    }
  }

  @Test("an anchor with no href, no text, or no closing tag does not break the text")
  func malformedAnchors() {
    #expect(links(FeedHTML.attributedParagraphs("<a name=\"top\">Top</a> of page")).isEmpty)
    #expect(
      FeedHTML.attributedParagraphs("Empty <a href=\"https://e.example\"></a>link.")
        .map { String($0.characters) } == "Empty link.")
    #expect(links(FeedHTML.attributedParagraphs("Empty <a href=\"https://e.example\"></a>link.")).isEmpty)
    #expect(
      links(FeedHTML.attributedParagraphs("<p>Open <a href=\"https://o.example\">to the end</p>"))
        == [Link(text: "to the end", url: "https://o.example")])
    // `abbr` and `audio` start with `a` but are not anchors.
    #expect(links(FeedHTML.attributedParagraphs("<abbr href=\"https://x.example\">X</abbr>")).isEmpty)
  }

  @Test("a link spanning a paragraph break links both halves but not the break")
  func linkAcrossBlocks() {
    let text = FeedHTML.attributedParagraphs(
      "<p><a href=\"https://x.example\">One</p><p>Two</a> three</p>")
    #expect(text.map { String($0.characters) } == "One\n\nTwo three")
    #expect(
      links(text) == [
        Link(text: "One", url: "https://x.example"), Link(text: "Two", url: "https://x.example"),
      ])
  }

  @Test("bare web addresses in plain text become links, without trailing punctuation")
  func bareURLsLink() {
    let text = FeedHTML.attributedParagraphs(
      "Sign up at https://example.com/news.\n\nSee (https://example.org/x?y=1), then rest.")
    #expect(
      links(text) == [
        Link(text: "https://example.com/news", url: "https://example.com/news"),
        Link(text: "https://example.org/x?y=1", url: "https://example.org/x?y=1"),
      ])
  }

  /// Plain-text show credits without explicit links.
  @Test("email addresses, www addresses and labelled handles become links")
  func plainAddressesAndHandlesLink() {
    let text = FeedHTML.attributedParagraphs(
      "Email: contact@example.org\n\nX: @TheExampleShow\n\n"
        + "Instagram: @TheExampleShow\n\nTikTok: @ExampleShow\n\n"
        + "For more Example Podcasts, head to www.example.org\n\n"
        + "Survey: https://survey.example.org/t/demo?show=example\n\n"
        + "Producer: Alex Example")
    #expect(
      links(text) == [
        Link(text: "contact@example.org", url: "mailto:contact@example.org"),
        Link(text: "@TheExampleShow", url: "https://x.com/TheExampleShow"),
        Link(text: "@TheExampleShow", url: "https://www.instagram.com/TheExampleShow"),
        Link(text: "@ExampleShow", url: "https://www.tiktok.com/@ExampleShow"),
        Link(text: "www.example.org", url: "https://www.example.org"),
        Link(
          text: "https://survey.example.org/t/demo?show=example",
          url: "https://survey.example.org/t/demo?show=example"),
      ])
  }

  @Test("handles link only under a platform label")
  func handlesNeedAPlatformLabel() {
    let text = FeedHTML.attributedParagraphs(
      "Thanks to @someone for the tip.\n\nProducer: @someone\n\nEpisode X: with @guest\n\n"
        + "Twitter/X: @show and @host\n\nBluesky: @show.bsky.social.")
    #expect(
      links(text) == [
        Link(text: "@show", url: "https://x.com/show"),
        Link(text: "@host", url: "https://x.com/host"),
        Link(text: "@show.bsky.social", url: "https://bsky.app/profile/show.bsky.social"),
      ])
  }

  @Test("a bare address inside an anchor's text keeps the anchor's destination")
  func anchorWinsOverBareURL() {
    let text = FeedHTML.attributedParagraphs(
      "<a href=\"https://tracker.example/r?u=1\">https://show.example</a>")
    #expect(links(text) == [Link(text: "https://show.example", url: "https://tracker.example/r?u=1")])
  }

  @Test("marker code points smuggled into the feed are removed, not obeyed")
  func injectedMarkersAreStripped() {
    let text = FeedHTML.attributedParagraphs("A\u{E001}B\u{E002}C <a href=\"https://x.example\">D</a>")
    #expect(text.map { String($0.characters) } == "ABC D")
    #expect(links(text) == [Link(text: "D", url: "https://x.example")])
  }

  @Test("the attributed text always has exactly the paragraphs text")
  func charactersMatchParagraphs() {
    let inputs: [String?] = [
      nil, "", "<p>   </p><br><div></div>", "<p>First.</p><p>Second.</p>",
      "<p>Line one\n   has   extra    spaces.</p>", "Cats &amp; dogs &mdash; friends.",
      " First paragraph.\n\n\n\nSecond   paragraph.\n  \nThird.\n",
      "Instagram: @show\nTwitter: @show\r\nEmail: hi@example.com",
      "Visit <a href=\"https://example.com\">our site</a>.\n\nSecond <em>paragraph</em>.",
      "<p>One\n\ntwo.</p>\n\n<p>Three</p>", "5 < 6",
      "<p> <a href=\"https://x.example\"> </a> </p><p>Text</p>",
      "<a href=\"https://x.example\">\n\nLead</a>\n\nTail",
    ]
    for input in inputs {
      #expect(
        FeedHTML.attributedParagraphs(input).map { String($0.characters) }
          == FeedHTML.paragraphs(input), "\(String(describing: input))")
    }
  }
}
