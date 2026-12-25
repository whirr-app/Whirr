import Foundation
import SwiftUI
import Testing

@testable import Whirr

/// A show-notes link is untrusted feed content: it is confirmed with its real host shown, or
/// refused, and never followed on the tap alone.
@Suite struct PodcastShowNotesLinkTests {
  @Test func webAndMailLinksAskFirstNamingTheHost() throws {
    let url = try #require(URL(string: "https://tracker.example.net/r?u=https://show.example"))
    #expect(
      ShowNotesLinkConfirmation.forTap(on: url)
        == ShowNotesLinkConfirmation(url: url, displayedTarget: "tracker.example.net"))
    let mail = try #require(URL(string: "mailto:hello@show.example"))
    #expect(ShowNotesLinkConfirmation.forTap(on: mail)?.url == mail)
  }

  @Test func linksThatCouldRunCodeOrOpenAnotherAppDoNothing() throws {
    for href in ["javascript:alert(1)", "data:text/html,hi", "file:///etc/hosts", "spotify:show:1"] {
      let url = try #require(URL(string: href))
      #expect(ShowNotesLinkConfirmation.forTap(on: url) == nil, "\(href)")
    }
  }

  @Test func linksDrawInTheTintAndUnderlinedWhileProseIsLeftAlone() {
    var text = AttributedString("Email: ")
    var address = AttributedString("hello@show.example")
    address.link = URL(string: "mailto:hello@show.example")
    text += address
    let styled = PodcastShowNotesText.styled(text)
    let runs = Array(styled.runs)
    #expect(runs.count == 2)
    #expect(runs[0].swiftUI.foregroundColor == nil)
    #expect(runs[0].swiftUI.underlineStyle == nil)
    #expect(runs[1].swiftUI.foregroundColor == AppChrome.tint)
    #expect(runs[1].swiftUI.underlineStyle == .single)
    #expect(String(styled.characters) == String(text.characters))
  }
}
