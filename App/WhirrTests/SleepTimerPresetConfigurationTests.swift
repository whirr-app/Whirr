import Testing

@testable import Whirr

@Suite("Sleep timer preset configuration")
struct SleepTimerPresetConfigurationTests {

  @Test("empty storage uses the bedtime-friendly defaults")
  func emptyStorageUsesDefaults() {
    #expect(SleepTimerPresetConfiguration.decode("").minutes == [15, 30, 45, 60])
  }

  @Test("stored presets sort while removing invalid and duplicate values")
  func storedPresetsAreSanitized() {
    let configuration = SleepTimerPresetConfiguration.decode("25,10,25,0,241,nope,90")
    #expect(configuration.minutes == [10, 25, 90])
    #expect(configuration.encoded == "10,25,90")
  }

  @Test("editing always retains at least one preset")
  func editingRetainsOnePreset() {
    let configuration = SleepTimerPresetConfiguration(minutes: [])
    #expect(configuration.minutes == SleepTimerPresetConfiguration.defaults)
  }

  /// Settings hides its reset row when there is nothing to reset, and asks before resetting.
  @Test("the presets know when they are the defaults and name them before a reset")
  func resetIsOfferedOnlyWhenCustomised() {
    #expect(SleepTimerPresetConfiguration.decode("").isDefault)
    #expect(SleepTimerPresetConfiguration.decode("60,45,30,15").isDefault)
    #expect(SleepTimerPresetConfiguration.decode("15,20,25,30").isDefault == false)
    #expect(
      SleepTimerPresetConfiguration.resetMessage
        == "Your sleep timers will go back to 15, 30, 45 and 60 minutes.")
  }

  @Test("typed minutes are kept within the allowed range, and anything else is ignored")
  func typedMinutesClamp() {
    #expect(SleepTimerPresetConfiguration.minutes(fromInput: " 20 ") == 20)
    #expect(SleepTimerPresetConfiguration.minutes(fromInput: "0") == 1)
    #expect(SleepTimerPresetConfiguration.minutes(fromInput: "999") == 240)
    #expect(SleepTimerPresetConfiguration.minutes(fromInput: "ten") == nil)
    #expect(SleepTimerPresetConfiguration.minutes(fromInput: "") == nil)
  }

  @Test("adding a timer sorts it in, and a duplicate or a full set changes nothing")
  func addingATimer() {
    let configuration = SleepTimerPresetConfiguration(minutes: [15, 45])
    #expect(configuration.adding(20).minutes == [15, 20, 45])
    #expect(configuration.adding(45) == configuration)

    let full = SleepTimerPresetConfiguration(minutes: [5, 10, 15, 20, 30, 60])
    #expect(full.adding(90) == full)
  }
}
