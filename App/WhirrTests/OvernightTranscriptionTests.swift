import AdSkip
import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// Overnight transcription's App step: when it may start, the night's caps, and the run record.
@MainActor
@Suite("Overnight transcription")
struct OvernightTranscriptionTests {
  private func conditions(
    power: Bool = true, lowPower: Bool = false, thermal: ProcessInfo.ThermalState = .nominal,
    onlyWhileCharging: Bool = false
  ) -> AdSkipAnalysisConditions.Snapshot {
    AdSkipAnalysisConditions.Snapshot(
      isLowPowerModeEnabled: lowPower, thermalState: thermal, isOnExternalPower: power,
      onlyWhileCharging: onlyWhileCharging)
  }

  private func identity(_ episode: String) -> AdSkipEpisodeIdentity {
    AdSkipEpisodeIdentity(source: .abs, accountId: 7, itemID: "item-\(episode)", episodeID: episode)
  }

  // MARK: - Conditions

  @Test func itStartsOnPowerOnceAdSkipHasDrained() {
    #expect(
      OvernightTranscription.skipReason(
        isEnabled: true, conditions: conditions(), hasAdSkipDrained: true) == nil)
  }

  @Test func itNeverStartsOffPowerEvenWithOnlyWhileChargingOff() {
    #expect(
      OvernightTranscription.skipReason(
        isEnabled: true, conditions: conditions(power: false, onlyWhileCharging: false),
        hasAdSkipDrained: true) == .notCharging)
  }

  @Test func theSettingHeatLowPowerAndAdSkipEachHoldItBack() {
    let skip = OvernightTranscription.skipReason
    #expect(skip(false, conditions(), true) == .settingOff)
    #expect(skip(true, conditions(lowPower: true), true) == .lowPowerMode)
    #expect(skip(true, conditions(thermal: .serious), true) == .warm)
    #expect(skip(true, conditions(thermal: .fair), true) == nil)
    #expect(skip(true, conditions(), false) == .adSkipBusy)
  }

  // MARK: - The night's budget

  @Test func aNewNightStartsAFreshBudget() {
    var lastNight = OvernightTranscription.NightBudget(night: "2026-11-29")
    lastNight.audioSeconds = 100
    #expect(
      OvernightTranscription.NightBudget.tonight(lastNight, night: "2026-11-30")
        == OvernightTranscription.NightBudget(night: "2026-11-30"))
    #expect(OvernightTranscription.NightBudget.tonight(lastNight, night: "2026-11-29") == lastNight)
  }

  @Test func aRoundAddsItsEpisodesOnceAndItsAudio() {
    var budget = OvernightTranscription.NightBudget(night: "n")
    budget.record(
      OvernightTranscriptionReport(
        ending: .preempted, started: [identity("a")], audioSeconds: 60))
    budget.record(
      OvernightTranscriptionReport(
        ending: .finished, started: [identity("a"), identity("b")], completed: 2,
        audioSeconds: 90))
    #expect(budget.startedEpisodes.count == 2)
    #expect(budget.audioSeconds == 150)
    #expect(budget.hasStarted(identity("b")))
    #expect(budget.hasStarted(identity("c")) == false)
  }

  @Test func theBudgetKeepsNoEpisodeOrShowIds() throws {
    var budget = OvernightTranscription.NightBudget(night: "n")
    budget.record(OvernightTranscriptionReport(ending: .finished, started: [identity("secret")]))
    let json = try #require(String(data: JSONEncoder().encode(budget), encoding: .utf8))
    #expect(json.contains("secret") == false)
    #expect(json.contains("item-") == false)
  }

  @Test func episodesFinishedEarlierTonightStillCountTowardTheCap() {
    var budget = OvernightTranscription.NightBudget(night: "n")
    let earlier = (0..<9).map { identity("done-\($0)") }
    let resuming = identity("partial")
    budget.record(OvernightTranscriptionReport(ending: .preempted, started: earlier + [resuming]))
    let fresh = (0..<3).map { identity("new-\($0)") }

    let tonight = OvernightTranscription.tonightsEpisodes(
      incomplete: [resuming] + fresh, playing: nil, upNext: [], hints: [:], budget: budget)

    // Nine finished and one resuming fill the ten.
    #expect(tonight == [resuming])
  }

  // MARK: - Run record

  @Test func theLogKeepsTheLastSixtyRuns() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let log = OvernightRunLog(directory: directory)
    for index in 0..<65 {
      log.append(record(night: "night-\(index)"))
    }
    let records = log.records()
    #expect(records.count == OvernightRunLog.capacity)
    #expect(records.first?.night == "night-5")
    #expect(records.last?.night == "night-64")
  }

  /// SECURITY.md rule 20: a closed set of numbers, enums and dates.
  @Test func aRunRecordHasOnlyItsClosedSetOfKeys() throws {
    var full = record(night: "n")
    full.endedAt = Date()
    full.end = .expired
    full.endReading = full.startReading
    full.deliverSeconds = 1
    full.refreshSeconds = 1
    full.analyseSeconds = 1
    full.transcribeSeconds = 1
    full.adSkipRemainingAtStart = 1
    full.adSkipRemainingAtEnd = 0
    full.transcriptionSkip = OvernightTranscription.Skip.adSkipBusy.rawValue
    full.cpuSeconds = 1
    let object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(full)) as? [String: Any])
    #expect(
      Set(object.keys) == [
        "night", "isRetry", "startedAt", "endedAt", "end", "startReading", "endReading",
        "deliverSeconds", "refreshSeconds", "analyseSeconds", "transcribeSeconds",
        "adSkipRemainingAtStart", "adSkipRemainingAtEnd", "transcriptionSkip",
        "transcriptionEndings", "episodesStarted", "episodesCompleted", "audioSeconds",
        "cpuSeconds",
      ])
    let reading = try #require(object["startReading"] as? [String: Any])
    #expect(Set(reading.keys) == ["battery", "externalPower", "thermal", "lowPower", "background"])
  }

  @Test func aTraceCountsEveryRoundAndWritesOnce() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let trace = OvernightRunTrace(log: OvernightRunLog(directory: directory), isRetry: false)
    trace.transcription(
      OvernightTranscription.Outcome(reports: [
        OvernightTranscriptionReport(
          ending: .preempted, started: [identity("a")], audioSeconds: 30),
        OvernightTranscriptionReport(
          ending: .capReached, started: [identity("a"), identity("b")], completed: 1,
          audioSeconds: 40),
      ]))
    trace.finish(.drained)
    trace.finish(.expired)

    let records = OvernightRunLog(directory: directory).records()
    #expect(records.count == 1)
    let written = try #require(records.first)
    #expect(written.end == .drained)
    #expect(written.transcriptionEndings == ["preempted", "capReached"])
    #expect(written.episodesStarted == 2)
    #expect(written.episodesCompleted == 1)
    #expect(written.audioSeconds == 70)
  }

  private func record(night: String) -> OvernightRunRecord {
    OvernightRunRecord(
      night: night, isRetry: false, startedAt: Date(timeIntervalSince1970: 1_790_000_000),
      startReading: OvernightRunRecord.Reading(
        battery: 0.5, externalPower: true, thermal: "nominal", lowPower: false, background: true))
  }
}
