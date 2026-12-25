import AppModel
import Foundation
import PlayerCore
import Testing

@testable import Whirr

/// The setup sheet's animation: its copy and the phases it steps through.
@MainActor
@Suite("Ad skip setup animation")
struct AdSkipSetupAnimationTests {
  @Test("the animation's receipt is the player's own wording, and VoiceOver hears one sentence")
  func animationCopy() {
    let receipt = PlaybackSkipReceipt(
      range: PlayerSkipRange(start: 100, end: 132, endsItem: false), sequence: 1)
    #expect(AdSkipSetupPresentation.receipt == AdSkipReceiptPresentation.text(for: receipt))
    #expect(
      AdSkipSetupPresentation.animationLabel
        == "Whirr hears an ad in one episode, finds the same audio in another, and skips it.")
  }

  @Test("each phase shows one line under the strips: a caption, then the receipt in its place")
  func animationPhases() {
    typealias Phase = AdSkipSetupAnimationPhase
    #expect(
      Set(Phase.allCases.compactMap(\.caption)) == Set(AdSkipSetupPresentation.captions.indices))
    // The receipt takes the caption's slot, so no phase holds space for a line it isn't showing.
    #expect(Phase.allCases.filter { $0.caption == nil } == [.skipped])
    let playheads = Phase.allCases.map(\.playhead)
    #expect(playheads == playheads.sorted())
    let barWidth = 1 / Double(Phase.barCount)
    #expect(abs(Phase.matched.playhead - Double(Phase.stretch.lowerBound) * barWidth) < 0.0001)
    #expect(abs(Phase.skipped.playhead - Double(Phase.stretch.upperBound) * barWidth) < 0.0001)
  }
}
