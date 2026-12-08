import AppModel
import Foundation
import Testing

/// A household member usually has the address they open Audiobookshelf with in a browser, not a
/// server base. Pasting it must give the base Whirr probes, and the field must show that base.
@Suite("Server address input")
struct ServerAddressInputTests {

  struct Case: Sendable, CustomTestStringConvertible {
    let typed: String
    let menu: ServerAddressScheme
    let url: String
    let display: String
    var testDescription: String { typed }
  }

  @Test(
    "a typed or pasted address reduces to the server base",
    arguments: [
      Case(typed: "nas.local:13378", menu: .http, url: "http://nas.local:13378", display: "nas.local:13378"),
      Case(typed: "books.example.org", menu: .https, url: "https://books.example.org", display: "books.example.org"),
      Case(
        typed: "http://nas.local:13378/audiobookshelf/library/abc?x=1", menu: .https,
        url: "http://nas.local:13378/audiobookshelf", display: "nas.local:13378/audiobookshelf"),
      Case(
        typed: "  <https://books.example.org/login/?redirect=%2F#top>  ", menu: .http,
        url: "https://books.example.org", display: "books.example.org"),
      Case(
        typed: "\"http://user:secret@192.168.1.20:13378/item/li_1\"", menu: .https,
        url: "http://192.168.1.20:13378", display: "192.168.1.20:13378"),
      Case(
        typed: "HTTPS://Books.Example.ORG/", menu: .http, url: "https://books.example.org", display: "books.example.org"
      ),
      Case(typed: "nas", menu: .http, url: "http://nas", display: "nas"),
      Case(typed: "100.101.1.2:13378", menu: .http, url: "http://100.101.1.2:13378", display: "100.101.1.2:13378"),
      Case(typed: "http://[fd12::1]:13378/", menu: .https, url: "http://[fd12::1]:13378", display: "[fd12::1]:13378"),
      Case(
        typed: "https://proxy.example.org//abs//", menu: .http, url: "https://proxy.example.org/abs",
        display: "proxy.example.org/abs"),
      Case(
        typed: "https://proxy.example.org/abs/feed/my-show", menu: .http, url: "https://proxy.example.org/abs",
        display: "proxy.example.org/abs"),
    ])
  func reducesToServerBase(_ input: Case) throws {
    let parsed = try #require(ServerAddressInput(text: input.typed, defaultScheme: input.menu))
    #expect(parsed.url.absoluteString == input.url)
    #expect(parsed.displayAddress == input.display)
  }

  @Test(
    "every web-client page and the feed route cut the path",
    arguments: [
      "account", "audiobook", "author", "batch", "collection", "config", "feed", "item", "library",
      "login", "oops", "playlist", "share", "upload",
    ])
  func everyClientSegmentCuts(segment: String) throws {
    let parsed = try #require(
      ServerAddressInput(text: "http://nas:13378/audiobookshelf/\(segment)/x/y", defaultScheme: .https))
    #expect(parsed.url.absoluteString == "http://nas:13378/audiobookshelf")
  }

  @Test("a path prefix with no client page is kept as typed")
  func unknownPrefixIsKept() throws {
    let parsed = try #require(ServerAddressInput(text: "https://example.org/tools/abs", defaultScheme: .http))
    #expect(parsed.url.absoluteString == "https://example.org/tools/abs")
  }

  @Test("a scheme in the text wins over the menu, and is reported back for the menu")
  func typedSchemeWins() throws {
    let parsed = try #require(ServerAddressInput(text: "http://nas:13378", defaultScheme: .https))
    #expect(parsed.scheme == .http)
    let unschemed = try #require(ServerAddressInput(text: "nas:13378", defaultScheme: .https))
    #expect(unschemed.scheme == .https)
  }

  @Test("a pasted scheme is never doubled")
  func pastedSchemeIsNotDoubled() throws {
    let parsed = try #require(ServerAddressInput(text: "https://books.example.org", defaultScheme: .https))
    #expect(parsed.url.host() == "books.example.org")
    #expect(parsed.url.absoluteString.contains("https://https") == false)
  }

  @Test(
    "unusable input is rejected rather than ignored",
    arguments: ["", "   ", "<>", "ftp://nas", "http://", "http://a b.com", "nas name"])
  func unusableInputIsRejected(text: String) {
    #expect(ServerAddressInput(text: text, defaultScheme: .https) == nil)
  }
}
