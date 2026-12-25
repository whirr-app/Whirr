import SyncEngine

extension PlaybackModel {
  /// Only the newly connected backend needs recovery. Chain it behind launch recovery so
  /// an immediate ABS play cannot race it, and leave the RSS session alone.
  public func recoverConnectedAccount(_ backend: any PlaybackSyncing) {
    let previous = recoveryTask
    recoveryTask = Task {
      await previous?.value
      guard !Task.isCancelled else { return }
      await backend.recoverOpenSessions()
    }
  }

  /// The same player, routing sync, device database and event bridge span a compatible
  /// rebuild. Replace the policies that depend on the signed-in account before publication.
  internal func rebind(to dependencies: AppDependencies, rateCoordinator: PlaybackRateCoordinator) {
    account = dependencies.account
    listeningQueue = dependencies.listeningQueueStoring
    continuation = dependencies.playbackContinuation
    requestReachabilityProbe = dependencies.requestReachabilityProbe
    nativePodcastSubscriptions = dependencies.nativePodcastSubscriptionsReading
    observeRuntimeSources(dependencies.listeningQueueReading)
    self.rateCoordinator = rateCoordinator
    rateCoordinator.itemDidLoad(loadedItemID)
    for task in trimObservationTasks { task.cancel() }
    trimObservationTasks.removeAll()
    trim = dependencies.trim
    if hasLoadedTrimTarget, let trim {
      observeTrimChanges(trim)
      refreshLoadedTrim()
    }
  }
}
