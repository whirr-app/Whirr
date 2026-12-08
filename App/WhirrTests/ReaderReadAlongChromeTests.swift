import AppModel
import Testing

@testable import Whirr

@Suite struct ReaderReadAlongChromeTests {
  typealias Chrome = ReaderReadAlongChrome

  @Test func theChromeFadesOnlyWhileFollowingPlays() {
    #expect(Chrome.hidesChrome(status: .following, isPlaying: true, isPresentingSheet: false))
    #expect(Chrome.hidesChrome(status: .following, isPlaying: false, isPresentingSheet: false) == false)
    #expect(Chrome.hidesChrome(status: .pausedByUser, isPlaying: true, isPresentingSheet: false) == false)
    #expect(Chrome.hidesChrome(status: .starting, isPlaying: true, isPresentingSheet: false) == false)
    #expect(Chrome.hidesChrome(status: nil, isPlaying: true, isPresentingSheet: false) == false)
  }

  @Test func anOpenSheetKeepsTheChrome() {
    #expect(Chrome.hidesChrome(status: .following, isPlaying: true, isPresentingSheet: true) == false)
  }

  @Test func thePillGoesWithTheChromeUnlessItHasSomethingToSay() {
    #expect(Chrome.showsPill(status: .following, chromeVisible: true))
    #expect(Chrome.showsPill(status: .following, chromeVisible: false) == false)
    #expect(Chrome.showsPill(status: .pausedByUser, chromeVisible: false))
    #expect(Chrome.showsPill(status: .lost, chromeVisible: false))
  }

  @Test func theScreenStaysOnWhileReadingAlongToPlayingAudio() {
    #expect(Chrome.keepsScreenAwake(status: .following, isPlaying: true))
    #expect(Chrome.keepsScreenAwake(status: .pausedByUser, isPlaying: true))
    #expect(Chrome.keepsScreenAwake(status: .starting, isPlaying: true))
    #expect(Chrome.keepsScreenAwake(status: .following, isPlaying: false) == false)
    #expect(Chrome.keepsScreenAwake(status: .lost, isPlaying: true) == false)
    #expect(Chrome.keepsScreenAwake(status: nil, isPlaying: true) == false)
  }
}
