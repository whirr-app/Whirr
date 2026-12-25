import AppModel
import Testing

@Suite struct PodcastDataSettingsPresentationTests {
  @Test("podcasts-only shows no footer and never names Audiobookshelf")
  func podcastsOnlyCopyDoesNotNameTheServer() {
    #expect(PodcastDataSettingsPresentation.sectionFooter(isPodcastsOnly: true) == nil)
    let message = PodcastDataSettingsPresentation.clearListeningConfirmMessage(isPodcastsOnly: true)
    #expect(message.contains("Audiobookshelf") == false)
  }

  @Test("the connected app keeps the footer and the server's stats caveat")
  func connectedCopyNamesTheServer() {
    #expect(
      PodcastDataSettingsPresentation.sectionFooter(isPodcastsOnly: false)
        == PodcastDataSettingsCopy.sectionFooter)
    #expect(
      PodcastDataSettingsPresentation.clearListeningConfirmMessage(isPodcastsOnly: false)
        == PodcastDataSettingsCopy.clearListeningConfirmMessage)
  }
}
