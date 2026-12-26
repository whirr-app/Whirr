import AppModel
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import TestSupport
import Testing

@testable import Whirr

@MainActor
@Suite struct OfflineAvailabilityPresentationTests {
  private static func resolvedStore(
    audio: [String: ItemDownloadPresence] = [:],
    items: [String: ItemDownloadPresence] = [:],
    episodes: [EpisodeDownloadKey: ItemDownloadPresence] = [:]
  ) async -> (DownloadStatusStore, FakeDownloadReading) {
    let reading = FakeDownloadReading()
    let store = DownloadStatusStore(downloadReading: reading)
    reading.pushPresence(items)
    reading.pushAudioPresence(audio)
    reading.pushEpisodePresence(episodes)
    await waitUntil { store.hasResolvedAudioPresence && store.hasResolvedPresence }
    return (store, reading)
  }

  @Test("only a confirmed absence of network makes a value")
  func onlyNoNetworkPathMakesAValue() async {
    let (store, _) = await Self.resolvedStore()
    #expect(OfflineAvailability.make(reachability: nil, downloadStatus: store) == nil)
    #expect(OfflineAvailability.make(reachability: .unknown, downloadStatus: store) == nil)
    #expect(OfflineAvailability.make(reachability: .reachable, downloadStatus: store) == nil)
    #expect(
      OfflineAvailability.make(
        reachability: .unreachable(.serverUnreachable, since: .now), downloadStatus: store) == nil)
    #expect(
      OfflineAvailability.make(
        reachability: .unreachable(.noNetworkPath, since: .now), downloadStatus: store) != nil)
  }

  @Test("equality ignores when the outage began")
  func equalityIgnoresSince() async {
    let (store, _) = await Self.resolvedStore()
    let earlier = OfflineAvailability.make(
      reachability: .unreachable(.noNetworkPath, since: Date(timeIntervalSince1970: 1)),
      downloadStatus: store)
    let later = OfflineAvailability.make(
      reachability: .unreachable(.noNetworkPath, since: Date(timeIntervalSince1970: 99)),
      downloadStatus: store)
    #expect(earlier == later)
  }

  @Test("a title dims by its audio, and an episode by its own presence")
  func dimsByAudioPresence() async {
    let (store, _) = await Self.resolvedStore(
      audio: ["book-done": .completed, "book-partial": .partial],
      episodes: [EpisodeDownloadKey(itemID: "show", episodeID: "ep-1"): .completed])
    let offline = OfflineAvailability.make(
      reachability: .unreachable(.noNetworkPath, since: .now), downloadStatus: store)

    #expect(offline.isUnplayable(itemID: "book-done", episodeID: nil) == false)
    #expect(offline.isUnplayable(itemID: "book-partial", episodeID: nil))
    #expect(offline.isUnplayable(itemID: "book-absent", episodeID: nil))
    #expect(offline.isUnplayable(itemID: "show", episodeID: "ep-1") == false)
    #expect(offline.isUnplayable(itemID: "show", episodeID: "ep-2"))
  }

  @Test("an ebook dims by its own download, since the reader opens only a file on disk")
  func ebooksDimByTheirDownload() async {
    let (store, _) = await Self.resolvedStore(
      items: ["ebook-done": .completed, "ebook-partial": .partial])
    let offline = OfflineAvailability.make(
      reachability: .unreachable(.noNetworkPath, since: .now), downloadStatus: store)

    #expect(offline.isUnplayable(itemID: "ebook-done", episodeID: nil, category: .ebook) == false)
    #expect(offline.isUnplayable(itemID: "ebook-partial", episodeID: nil, category: .ebook))
    #expect(offline.isUnplayable(itemID: "ebook-absent", episodeID: nil, category: .ebook))
    #expect(offline.isUnplayable(itemID: "book", episodeID: nil, category: .audiobook))
  }

  @Test("nothing dims before download presence has resolved")
  func nothingDimsBeforePresenceResolves() {
    let store = DownloadStatusStore(downloadReading: FakeDownloadReading())
    let offline = OfflineAvailability.make(
      reachability: .unreachable(.noNetworkPath, since: .now), downloadStatus: store)

    #expect(offline.isUnplayable(itemID: "book-absent", episodeID: nil) == false)
  }

  @Test("online, nothing dims")
  func onlineNothingDims() {
    let online: OfflineAvailability? = nil
    #expect(online.isUnplayable(itemID: "book-absent", episodeID: nil) == false)
  }

  @Test("the offline fade lifts under Increase Contrast and is absent when not dimmed")
  func dimOpacity() {
    #expect(CoverOfflineDim.opacity(isDimmed: false, contrast: .standard) == 1)
    #expect(CoverOfflineDim.opacity(isDimmed: true, contrast: .standard) == 0.45)
    #expect(CoverOfflineDim.opacity(isDimmed: true, contrast: .increased) == 0.6)
  }

  @Test("a detail page shows the offline line only for a title that can't play")
  func detailLine() async {
    let (store, _) = await Self.resolvedStore(
      audio: ["book-done": .completed],
      episodes: [EpisodeDownloadKey(itemID: "show", episodeID: "ep-1"): .completed])
    let offline = OfflineAvailability.make(
      reachability: .unreachable(.noNetworkPath, since: .now), downloadStatus: store)
    let line = UnavailableOfflineLine.text

    #expect(line(OfflineTitle(itemID: "book-absent"), offline) == ItemDownloadCopy.unavailableOffline)
    #expect(line(OfflineTitle(itemID: "book-done"), offline) == nil)
    #expect(line(OfflineTitle(itemID: "show", episodeID: "ep-1"), offline) == nil)
    #expect(line(OfflineTitle(itemID: "show", episodeID: "ep-2"), offline) != nil)
    #expect(line(OfflineTitle(itemID: "ebook", category: .ebook), offline) != nil)
    #expect(line(OfflineTitle(itemID: "book-absent"), nil) == nil, "online, no line")
  }

  @Test("a string-labelled card appends the offline copy only when dimmed")
  func spokenLabel() {
    #expect(OfflineAvailability.spokenLabel("Ocean", isUnplayable: false) == "Ocean")
    #expect(
      OfflineAvailability.spokenLabel("Ocean", isUnplayable: true)
        == "Ocean, \(ItemDownloadCopy.unavailableOffline)")
    #expect(OfflineAvailability.spokenLabel("", isUnplayable: false) == "")
    #expect(
      OfflineAvailability.spokenLabel("", isUnplayable: true) == ItemDownloadCopy.unavailableOffline,
      "a listed native episode has no availability text to join to")
  }
}
