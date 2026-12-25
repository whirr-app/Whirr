import AppModel
import Foundation
import Persistence
import SwiftUI
import SyncEngine
import TestSupport
import Testing

@testable import Whirr

/// Settings reads no playback anywhere,
/// yet its pages hold the speed, skip and theme pickers that are menus. Each page is shown while a
/// title plays and, since each page root builds its own pickers, must not rebuild at all. Regression guards: nothing in Settings follows
/// the playhead, so there is no positive control.
@MainActor
@Suite("Render budget: Settings and reader", .serialized, .timeLimit(.minutes(1)))
struct RenderBudgetSettingsTests {
  @Test func settingsRoot() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      SettingsView(
        account: FakeAccountLifecycle(), downloadPreferences: FakeDownloadPreferences(),
        resolutionCenterAccess: NoOpResolutionCenterAccess(),
        subscriptionOPMLModel: PodcastSubscriptionOPMLModel(), storageReading: FakeStorageReading(),
        playbackRate: run.session.playbackRate, playback: run.session.playback,
        manageDownloadsDestination: { EmptyView() },
        resolutionCenterDestination: { EmptyView() }, onLoggedOut: {}),
      expectsProbes: ["SettingsView"])
    expectRenderBudget(run.probe, menuSources: ["SettingsView"])
  }

  @Test func playbackSettings() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      NavigationStack { PlaybackSettingsView(playbackRate: run.session.playbackRate, mode: .connected) },
      expectsProbes: ["PlaybackSettingsView"])
    expectRenderBudget(
      run.probe, menuSources: ["PlaybackSettingsView", "SleepTimerSettingsSection"])
  }

  @Test func downloadSettings() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      NavigationStack {
        DownloadSettingsView(
          model: SettingsModel(
            downloadPreferences: FakeDownloadPreferences(), account: FakeAccountLifecycle(),
            storageReading: FakeStorageReading()),
          resolution: ResolutionCenterModel(access: NoOpResolutionCenterAccess()),
          artworkCache: ArtworkCacheModel(access: NoOpArtworkCacheAccess()),
          manageDownloadsDestination: { EmptyView() },
          resolutionCenterDestination: { EmptyView() }, mode: .connected)
      },
      expectsProbes: ["DownloadSettingsView"])
    expectRenderBudget(run.probe, menuSources: ["DownloadSettingsView"])
  }

  @Test func podcastSettings() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let notifications = HarnessNotificationOffer.shared.notificationModel
    await run.measure(
      NavigationStack {
        PodcastSettingsView(
          reading: NoOpPodcastSettingsAccess(), writing: NoOpPodcastSettingsAccess(),
          podcastReading: HarnessPodcastReading(scenario: .offline),
          podcastRefreshing: HarnessPodcastRefreshing(scenario: .offline),
          playbackRate: run.session.playbackRate, playback: run.session.playback,
          notificationModel: notifications, subscriptionOPMLModel: PodcastSubscriptionOPMLModel())
      },
      expectsProbes: ["PodcastSettingsView"])
    expectRenderBudget(run.probe, menuSources: ["PodcastSettingsView"])
  }

  /// Podcasts settings' own page, pushed from the Podcasts row.
  @Test func podcastsSettings() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(
      NavigationStack { PodcastsSettingsView(scope: .connected) }, expectsProbes: ["PodcastsSettingsView"])
    expectRenderBudget(run.probe, menuSources: ["PodcastsSettingsView"])
  }

  @Test func homeSettings() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    await run.measure(NavigationStack { HomeSettingsView() }, expectsProbes: ["HomeSettingsView"])
    expectRenderBudget(run.probe, menuSources: ["HomeSettingsView"])
  }

  /// The reader without read-along. Its toolbar ellipsis `Menu`
  /// is built in `ReaderView`'s own body, so the root is the menu source.
  @Test func reader() async throws {
    let run = try #require(await RenderBudgetRun.playing())
    let session = run.session
    await run.measure(
      NavigationStack {
        ReaderView(
          itemID: UIHarnessFixtures.readerItemID, title: UIHarnessFixtures.readerTitle,
          category: .ebook, stateReading: session.readerStateReading, progress: session.readerProgress,
          preferencesStore: session.readerPreferencesStore, downloadIntents: session.downloadIntents,
          renderer: session.readerRenderer, appLifecycle: session.appLifecycle,
          injectedTOC: UIHarnessReaderScenario.tocEntries)
      },
      expectsProbes: ["ReaderView"])
    expectRenderBudget(run.probe, menuSources: ["ReaderView"])
  }
}
