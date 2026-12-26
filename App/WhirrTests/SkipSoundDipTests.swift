import Testing

@testable import Whirr

@MainActor
@Suite("Ad skip dip")
struct SkipSoundDipTests {
  /// A clock that moves only when the dip waits, by `stride` a time.
  private final class ManualClock {
    var now = Duration.seconds(100)
    var stride = Duration.milliseconds(25)
  }

  private func dip(on clock: ManualClock, levels: @escaping (Double) -> Void) -> SkipSoundDip {
    SkipSoundDip(
      apply: levels, now: { clock.now },
      wait: { _ in
        try Task.checkCancellation()
        clock.now += clock.stride
      })
  }

  @Test func holdsThenRecoversToFull() async {
    var levels: [Double] = []
    let dip = dip(on: ManualClock()) { levels.append($0) }
    dip.run()
    #expect(levels == [SkipSoundDip.floor], "the programme drops before the chime is heard")
    await dip.running?.value
    #expect(levels.last == 1)
    #expect(levels == levels.sorted())
    #expect(levels.filter { $0 == SkipSoundDip.floor }.count > 10)
  }

  @Test func aLateWakeUpRestoresAtOnce() async {
    let clock = ManualClock()
    clock.stride = .seconds(30)
    var levels: [Double] = []
    let dip = dip(on: clock) { levels.append($0) }
    dip.run()
    await dip.running?.value
    #expect(levels == [SkipSoundDip.floor, 1])
  }

  @Test func aSecondSkipStartsTheDipAgainAndStillEndsAtFull() async {
    var levels: [Double] = []
    let dip = dip(on: ManualClock()) { levels.append($0) }
    dip.run()
    let first = dip.running
    dip.run()
    await first?.value
    await dip.running?.value
    #expect(Array(levels.prefix(2)) == [SkipSoundDip.floor, SkipSoundDip.floor])
    #expect(levels.filter { $0 == 1 }.count == 1, "the replaced dip must not lift the programme early")
    #expect(levels.last == 1)
  }
}
