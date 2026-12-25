import Foundation
import TestSupport
import Testing
import UIKit

@testable import Whirr

/// Leaving Whirr: ad skip drains under the background time iOS grants, and pauses if that time runs
/// out first, unless audio is keeping the process alive.
@MainActor
@Suite("Ad skip background grace")
struct AdSkipBackgroundGraceTests {

  @MainActor
  final class Fake {
    var begun = 0
    var ended: [UIBackgroundTaskIdentifier] = []
    var paused = 0
    var resumed = 0
    var playing = false
    var refuses = false
    var expire: (@MainActor () -> Void)?
    let drainGate = TestGate<Void>(label: "AdSkipBackgroundGrace drain", ignoresCancellation: true)
    var drained = false

    init() { drainGate.hold() }

    var hooks: AdSkipBackgroundGrace.Hooks {
      AdSkipBackgroundGrace.Hooks(
        begin: { expired in
          guard self.refuses == false else { return nil }
          self.begun += 1
          self.expire = expired
          return UIBackgroundTaskIdentifier(rawValue: self.begun)
        },
        end: { self.ended.append($0) },
        drain: {
          await self.drainGate.pass()
          self.drained = true
        },
        pause: { self.paused += 1 },
        resume: { self.resumed += 1 },
        isKeptAwake: { self.playing })
    }
  }

  @Test func leavingAsksForTimeAndHandsItBackOnceAnalysisDrains() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    #expect(fake.begun == 1)
    #expect(fake.ended.isEmpty)

    fake.drainGate.release()
    #expect(await waitUntil("ended") { fake.ended.count == 1 })
    #expect(fake.paused == 0)
  }

  @Test func timeRunningOutPausesAnalysisBeforeHandingItBack() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    fake.expire?()
    #expect(await waitUntil("ended") { fake.ended.count == 1 })
    #expect(fake.paused == 1)

    // The drain finishing later ends nothing more.
    fake.drainGate.release()
    #expect(await waitUntil("drained") { fake.drained })
    #expect(fake.ended.count == 1)
  }

  @Test func timeRunningOutWhileKeptAwakeLeavesAnalysisRunning() async {
    let fake = Fake()
    fake.playing = true
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    fake.expire?()
    #expect(await waitUntil("ended") { fake.ended.count == 1 })
    #expect(fake.paused == 0)
    fake.drainGate.release()
  }

  @Test func returningHandsTheTimeBackAndALateExpiryDoesNothing() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    grace.willEnterForeground()
    #expect(fake.ended.count == 1)

    fake.expire?()
    fake.drainGate.release()
    #expect(await waitUntil("drained") { fake.drained })
    #expect(fake.ended.count == 1)
    #expect(fake.paused == 0)
  }

  @Test func aRefusedRequestDrainsNothingAndEndsNothing() async {
    let fake = Fake()
    fake.refuses = true
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    fake.drainGate.release()
    #expect(fake.ended.isEmpty)
    #expect(fake.drained == false)
  }

  @Test func leavingAgainAfterReturningAsksForFreshTime() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    grace.willEnterForeground()
    grace.didEnterBackground()
    #expect(fake.begun == 2)
    fake.drainGate.release()
    #expect(await waitUntil("both ended") { fake.ended.count == 2 })
  }

  @Test func playbackStartingAfterAPauseLetsAnalysisRunAgain() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    fake.expire?()
    #expect(await waitUntil("paused") { fake.paused == 1 })

    grace.playbackStarted()
    #expect(await waitUntil("resumed") { fake.resumed == 1 })
    // Only once per pause.
    grace.playbackStarted()
    fake.drainGate.release()
    #expect(await waitUntil("drained") { fake.drained })
    #expect(fake.resumed == 1)
  }

  @Test func playbackStartingWithoutAPauseResumesNothing() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    grace.playbackStarted()
    fake.drainGate.release()
    #expect(await waitUntil("ended") { fake.ended.count == 1 })
    #expect(fake.resumed == 0)
  }

  @Test func returningClearsThePauseSoLaterPlaybackResumesNothing() async {
    let fake = Fake()
    let grace = AdSkipBackgroundGrace(hooks: fake.hooks)
    grace.didEnterBackground()
    fake.expire?()
    #expect(await waitUntil("paused") { fake.paused == 1 })
    grace.willEnterForeground()
    grace.playbackStarted()
    fake.drainGate.release()
    #expect(await waitUntil("drained") { fake.drained })
    #expect(fake.resumed == 0)
  }
}
