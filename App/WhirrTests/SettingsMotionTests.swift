import SwiftUI
import Testing

@testable import Whirr

@Suite("Settings motion and sizing")
struct SettingsMotionTests {

  @Test("a load-state swap animates, and is a plain swap under Reduce Motion")
  func contentSwapRespectsReduceMotion() {
    #expect(SettingsMotion.contentSwapAnimation(reduceMotion: false) == .smooth(duration: 0.3))
    #expect(SettingsMotion.contentSwapAnimation(reduceMotion: true) == nil)
  }

  @Test("a row's detail wraps at accessibility sizes instead of truncating")
  func detailWrapsAtAccessibilitySizes() {
    #expect(SettingsMotion.detailLineLimit(isAccessibilitySize: false) == 1)
    #expect(SettingsMotion.detailLineLimit(isAccessibilitySize: true) == nil)
  }
}
