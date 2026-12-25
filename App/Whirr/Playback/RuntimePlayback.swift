import AppModel
import Persistence
import SyncEngine

/// Passed by AppRuntime only across rebuilds. The session, event consumer and configured
/// tracks have one lifetime, even when the shell and endpoint clients are replaced.
@MainActor
final class RuntimePlayback {
  private(set) var identity: AccountIdentity?
  private let hardware: PlaybackHardware
  let networkConditions = NetworkConditionsReducer(path: RealPathObserving(), power: RealPowerObserving())
  var model: PlaybackModel?
  private(set) var accountCoordinator: PlaybackSessionCoordinator?
  private var router: RoutingPlaybackSyncing?
  private var configured: StreamConfiguringPlaybackSyncing?
  var deleteFinished: @Sendable (String, String?) async -> Void = { _, _ in }
  var reapNative: @Sendable () async -> Void = {}

  init(hardware: PlaybackHardware, identity: AccountIdentity?) {
    self.hardware = hardware
    self.identity = identity
  }

  func canContinue(hardware: PlaybackHardware, identity: AccountIdentity?) -> Bool {
    self.hardware === hardware && model?.isQuiescedForLogout == false
      && (accountCoordinator == nil || (identity != nil && self.identity == identity))
  }

  /// A retained outgoing root (for example a CarPlay action) must not drive the new
  /// hardware or keep draining the previous account after an incompatible replacement.
  func retire() {
    configured?.retire()
    if let configured, LookBackComposition.streamCredentials as AnyObject? === configured {
      LookBackComposition.streamCredentials = nil
    }
    model?.retireForAccountChange()
    if let accountCoordinator {
      Task { await accountCoordinator.retireForAccountChange() }
    }
  }

  func bind(
    identity: AccountIdentity?, coordinator: PlaybackSessionCoordinator?,
    makeNative: () -> RSSPlaybackCoordinator
  ) -> StreamConfiguringPlaybackSyncing {
    self.identity = identity
    if let configured, let router {
      if accountCoordinator == nil, let coordinator {
        router.connectAccount(coordinator)
        model?.recoverConnectedAccount(coordinator)
      }
      accountCoordinator = coordinator
      LookBackComposition.streamCredentials = configured
      return configured
    }
    accountCoordinator = coordinator
    let router = RoutingPlaybackSyncing(abs: coordinator ?? InertPlaybackSync(), rss: makeNative())
    let configured = StreamConfiguringPlaybackSyncing(underlying: router, engine: hardware.engine)
    self.router = router
    self.configured = configured
    LookBackComposition.streamCredentials = configured
    LookBackComposition.networkConditions = networkConditions
    return configured
  }
}
