import AppModel
import Persistence
import SwiftUI

/// What the setup sheet's Download New Episodes row reads and writes: the same podcast settings
/// accesses Settings › Podcasts › Downloads uses. Set once in `RootView`; nil (the UI harness,
/// previews) leaves the row out.
struct AdSkipSetupDependencies {
  let podcastSettingsReading: any PodcastSettingsReading
  let podcastSettingsWriting: any PodcastSettingsWriting
  let nativePodcastSettingsAccess: (any (PodcastSettingsReading & PodcastSettingsWriting))?
  let nativePodcastSubscriptionsReading: any NativePodcastSubscriptionsReading

  init(
    podcastSettingsReading: any PodcastSettingsReading,
    podcastSettingsWriting: any PodcastSettingsWriting,
    nativePodcastSettingsAccess: (any (PodcastSettingsReading & PodcastSettingsWriting))?,
    nativePodcastSubscriptionsReading: any NativePodcastSubscriptionsReading
  ) {
    self.podcastSettingsReading = podcastSettingsReading
    self.podcastSettingsWriting = podcastSettingsWriting
    self.nativePodcastSettingsAccess = nativePodcastSettingsAccess
    self.nativePodcastSubscriptionsReading = nativePodcastSubscriptionsReading
  }

  init(_ dependencies: AppDependencies) {
    self.init(
      podcastSettingsReading: dependencies.podcastSettingsReading,
      podcastSettingsWriting: dependencies.podcastSettingsWriting,
      nativePodcastSettingsAccess: dependencies.nativePodcastSettingsAccess,
      nativePodcastSubscriptionsReading: dependencies.nativePodcastSubscriptionsReading)
  }
}

extension EnvironmentValues {
  @Entry var adSkipSetupDependencies: AdSkipSetupDependencies? = nil
}

/// Which download defaults the setup sheet's row would switch on, decided from what has loaded.
enum AdSkipSetupDownloadsPresentation {
  typealias Scope = PodcastSettingsViewPresentation.DownloadDefaultsScope

  struct Source: Equatable {
    var isLoaded: Bool
    var isOn: Bool
  }

  /// The scopes Turn On switches on; empty leaves the row out. Every scope the account uses must
  /// have loaded: a store that never reports (no account outside podcasts-only) would otherwise
  /// show a switch that writes nowhere. With every applicable scope already on there is nothing
  /// to offer.
  static func targets(scopes: [Scope], server: Source, direct: Source?) -> [Scope] {
    var targets: [Scope] = []
    for scope in scopes {
      guard let source = scope == .server ? server : direct, source.isLoaded else { return [] }
      if source.isOn == false { targets.append(scope) }
    }
    return targets
  }
}

/// The setup sheet's podcast settings models. Built only inside the presented sheet: each model
/// opens two database observations as it is made.
@MainActor
@Observable
final class AdSkipSetupDownloads {
  typealias Scope = AdSkipSetupDownloadsPresentation.Scope

  private let server: PodcastSettingsModel
  private let direct: PodcastSettingsModel?
  @ObservationIgnored private let subscriptions: any NativePodcastSubscriptionsReading
  /// Nil until the preference has reported, which leaves the row out.
  private var nativeSubscriptionsEnabled: Bool?

  init(_ dependencies: AdSkipSetupDependencies) {
    server = PodcastSettingsModel(
      reading: dependencies.podcastSettingsReading, writing: dependencies.podcastSettingsWriting)
    direct = dependencies.nativePodcastSettingsAccess.map {
      PodcastSettingsModel(reading: $0, writing: $0)
    }
    subscriptions = dependencies.nativePodcastSubscriptionsReading
  }

  func follow() async {
    for await enabled in subscriptions.observeEnabled() {
      nativeSubscriptionsEnabled = enabled
    }
  }

  /// Decided as Settings › Podcasts › Downloads decides which defaults it shows.
  var targets: [Scope] {
    guard let nativeSubscriptionsEnabled else { return [] }
    let scopes = PodcastSettingsViewPresentation.downloadDefaultsScopes(
      showRows: server.showRows, nativeSubscriptionsEnabled: nativeSubscriptionsEnabled,
      hasDirectFeedDefaults: direct != nil)
    return AdSkipSetupDownloadsPresentation.targets(
      scopes: scopes, server: Self.source(server), direct: direct.map(Self.source))
  }

  /// Switches each scope's default on. In podcasts-only both scopes are the device's own store,
  /// written twice; the second write finds it on and changes nothing. False if any write failed.
  func turnOn(_ scopes: [Scope]) async -> Bool {
    var succeeded = true
    for scope in scopes {
      guard let model = scope == .server ? server : direct else { continue }
      await model.setAutoDownloadEnabled(true)
      if model.actionErrorMessage != nil { succeeded = false }
    }
    return succeeded
  }

  private static func source(_ model: PodcastSettingsModel) -> AdSkipSetupDownloadsPresentation.Source {
    .init(isLoaded: model.state == .loaded, isOn: model.global.autoDownloadEnabled)
  }
}
