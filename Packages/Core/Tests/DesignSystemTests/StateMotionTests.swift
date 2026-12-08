import SwiftUI
import Testing

@testable import DesignSystem

@Suite("State motion")
@MainActor
struct StateMotionTests {

  @Test("state crossfade eases in and out, and Reduce Motion makes it a cut")
  func crossfadeHonoursReduceMotion() {
    #expect(StateMotion.crossfade(reduceMotion: false) == .easeInOut(duration: 0.22))
    #expect(StateMotion.crossfade(reduceMotion: true) == nil)
  }

  @Test("a changing figure or bar eases, and Reduce Motion lands it at once")
  func valueChangeHonoursReduceMotion() {
    #expect(StateMotion.valueChange(reduceMotion: false) == .smooth(duration: 0.3))
    #expect(StateMotion.valueChange(reduceMotion: true) == nil)
  }

  @Test("entering and leaving a mode such as selection animates, and Reduce Motion removes it")
  func modeChangeHonoursReduceMotion() {
    #expect(StateMotion.modeChange(reduceMotion: false) == .default)
    #expect(StateMotion.modeChange(reduceMotion: true) == nil)
  }

  @Test("the crossfade is never faster than a value change would read as a jump")
  func crossfadeIsShort() {
    #expect(StateMotion.crossfadeDuration <= 0.25)
    #expect(StateMotion.crossfadeDuration >= 0.15)
  }

  @Test("placeholder rows clamp their count so a caller cannot draw none or a runaway list")
  func placeholderRowCountClamps() {
    #expect(PlaceholderRowsView.resolvedRowCount(0) == 1)
    #expect(PlaceholderRowsView.resolvedRowCount(6) == 6)
    #expect(PlaceholderRowsView.resolvedRowCount(500) == PlaceholderRowsView.maximumRowCount)
  }

  @Test("placeholder rows vary their line widths so the column does not read as a grid of bars")
  func placeholderRowSamplesVary() {
    let titles = (0..<4).map { PlaceholderRowsView.titleSample(forRow: $0) }
    #expect(Set(titles).count == titles.count)
    #expect(PlaceholderRowsView.titleSample(forRow: 0) == PlaceholderRowsView.titleSample(forRow: 4))
  }

  @Test("placeholder shelves clamp both counts")
  func placeholderShelfCountsClamp() {
    #expect(PlaceholderShelvesView.resolvedShelfCount(0) == 1)
    #expect(PlaceholderShelvesView.resolvedShelfCount(40) == PlaceholderShelvesView.maximumShelfCount)
  }
}
