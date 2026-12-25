import Testing

@testable import Whirr

@MainActor
struct PodcastCutsSettingsTests {
  @Test(arguments: [0, 15, 30, 45, 60, 90, 120])
  func presetRestoresCustomLabel(seconds: Int) {
    let chips = PodcastCutsSettingsView.chips(seconds: seconds)
    #expect(chips.map(\.title) == ["Off", "15s", "30s", "45s", "1m", "1m 30s", "2m", "Custom"])
    #expect(chips.filter(\.isSelected).map(\.id) == [.preset(seconds)])
  }

  @Test func customDurationRemainsEditable() {
    let chips = PodcastCutsSettingsView.chips(seconds: 72)
    #expect(chips.filter(\.isSelected).map(\.id) == [.custom])
    #expect(chips.last?.title == "1m 12s")
    #expect(chips.last?.accessibilityLabel.contains("Custom") == true)
  }

  @Test func wheelBoundaries() {
    #expect(PodcastCutDurationSheet.secondsRange(minutes: 0) == 0...59)
    #expect(PodcastCutDurationSheet.secondsRange(minutes: 9) == 0...59)
    #expect(PodcastCutDurationSheet.secondsRange(minutes: 10) == 0...0)
  }
}
