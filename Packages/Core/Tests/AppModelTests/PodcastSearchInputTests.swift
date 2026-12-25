import AppModel
import Testing

@Suite("Podcast search input classification")
struct PodcastSearchInputTests {
  @Test(
    "Show titles stay searchable",
    arguments: [
      "History: Rome", "S1:E2", "Mission:Impossible", "Hidden Brain 2.0?", "Vol.1/2", "Dr.Who?",
      "Dr. Death", "99.9", "Pod@Night", "foo@bar", "10:30 Club", "Serial:Season 1",
    ])
  func titlesAreTerms(_ title: String) {
    #expect(PodcastSearchInput(title) == .term(title))
  }

  @Test("Surrounding whitespace is trimmed and blank input is empty")
  func whitespace() {
    #expect(PodcastSearchInput("  The Daily \n") == .term("The Daily"))
    #expect(PodcastSearchInput(" \n\t ") == .empty)
  }

  @Test(
    "Supported links are normalised",
    arguments: [
      ("https://feeds.example.com/rss", "https://feeds.example.com/rss"),
      ("HTTPS://feeds.example.com/rss", "https://feeds.example.com/rss"),
      ("http://feeds.example.com/rss", "http://feeds.example.com/rss"),
      ("feed://feeds.example.com/rss", "https://feeds.example.com/rss"),
      ("itpc://feeds.example.com/rss", "https://feeds.example.com/rss"),
      ("pcast://feeds.example.com/rss", "https://feeds.example.com/rss"),
      (" https://podcasts.apple.com/us/podcast/id123 \n", "https://podcasts.apple.com/us/podcast/id123"),
    ])
  func links(_ input: String, _ expected: String) {
    #expect(PodcastSearchInput(input) == .link(expected))
  }

  @Test(
    "Address-like input never becomes a directory term",
    arguments: [
      "feeds.example.com/rss", "www.example.com", "example.com/feed?token=secret",
      "user:secret@feeds.example.com/rss", "listener@example.com", "https://feeds.example.com/a b",
      "podcast://feeds.example.com/rss", "ftp://example.com/feed", "https:feeds.example.com",
      "feed:https://example.com", "javascript:alert(1)", "//feeds.example.com/rss", "https:///rss",
      "Listen at https://example.com/rss",
    ])
  func addressesAreInvalidLinks(_ input: String) {
    #expect(PodcastSearchInput(input) == .invalidLink)
  }
}
