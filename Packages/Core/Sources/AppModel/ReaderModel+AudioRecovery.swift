import Foundation
import Persistence

/// What a reader action needs before it can run, from the audio format's own status.
/// A pure derivation, so the player and the reader read the
/// same answer.
public enum ReaderAudioNeed: Equatable, Sendable {
  /// On the phone: the action runs.
  case ready
  /// Not on the phone and not requested: ask before downloading it.
  case absent
  /// Requested and moving, or held: wait, naming the status.
  case waiting(ItemDownloadStatus)
  /// Paused, interrupted or failed: wait, offering Try Again.
  case stalled(ItemDownloadStatus)

  public init(audio: ItemDownloadStatus) {
    switch audio {
    case .completed: self = .ready
    case .notDownloaded, .deleting: self = .absent
    case .waitingForWiFi, .queued, .downloading: self = .waiting(audio)
    case .paused, .pausedAuth, .interrupted, .failed: self = .stalled(audio)
    }
  }
}

/// Waiting for a missing audiobook. The action waits
/// in `pendingPickUp`, the slot the speech model's install already uses, so there is one pending
/// action per reader. Stopping the wait never cancels the shared download, and nothing here
/// starts playback or moves the page until the action itself runs.
@MainActor
extension ReaderModel {
  /// Downloads the audiobook the last action asked for, then runs that action once it is here.
  public func confirmAudioDownload() {
    guard pickUp == .needsAudio, pendingPickUp != nil else { return }
    didRequestAudio = true
    pickUp = .waitingForAudio(.queued)
    let downloadIntents = self.downloadIntents
    let itemID = self.itemID
    Task { [weak self] in
      do {
        try await downloadIntents.requestDownload(itemID: itemID)
      } catch {
        guard let self, self.pendingPickUp != nil, self.didClose == false else { return }
        self.cancelAudioWait()
        self.pendingPickUp = nil
        self.pickUp = .audioRequestFailed
      }
    }
  }

  /// Try Again on a paused, interrupted or failed audiobook. Item-wide, which never deletes.
  public func retryAudioDownload() {
    guard case .waitingForAudio(let status) = pickUp,
      case .stalled = ReaderAudioNeed(audio: status)
    else { return }
    let downloadIntents = self.downloadIntents
    let itemID = self.itemID
    Task { try? await downloadIntents.resumeItemDownload(itemID: itemID) }
  }

  /// The message for the audiobook's dialog, naming what the waiting action is for.
  public var audioDialogMessage: String? {
    guard pickUp == .needsAudio, let pendingPickUp else { return nil }
    return ReaderCopy.audioDialogMessage(for: pendingPickUp)
  }

  /// Runs `action` now when the audiobook is on the phone; otherwise asks for it, or waits for
  /// one already on its way. Replaces any earlier wait.
  func startWhenAudioReady(_ action: ReaderPickUpAction) {
    guard state == .reading, didClose == false, let audio = pickUpDependencies?.audio else {
      return
    }
    if case .finding = pickUp { return }
    if pickUp == .installingAsset { return }
    cancelAudioWait()
    pickUpTask?.cancel()
    pendingPickUp = action
    let statuses = audio.observeAudioDownloadStatus(itemID: itemID)
    // The wait is the action's own task, so a caller awaiting `pickUpTask` sees it through.
    let task = Task { [weak self] in
      for await status in statuses {
        guard let self, Task.isCancelled == false, self.didClose == false else { return }
        guard self.pendingPickUp == action else { return }
        if await self.advanceAudioWait(action, need: ReaderAudioNeed(audio: status)) { return }
      }
    }
    pickUpTask = task
    audioWaitTask = task
  }

  /// A Read from here whose request came back nil: the audiobook went missing (an offer taken
  /// after its download was removed), so ask for it again instead of failing. With the audio
  /// on the phone the nil means it could not load, which stays a failure.
  func recoverMissingAudio(for action: ReaderPickUpAction) async {
    guard didClose == false, let audio = pickUpDependencies?.audio else { return }
    if await audio.isAudioDownloaded(itemID: itemID) {
      pickUp = .failed
      return
    }
    pickUp = nil
    startWhenAudioReady(action)
  }

  /// Ends a wait for the audiobook, and the action it held, without touching the download.
  func endAudioWait() {
    guard
      audioWaitTask != nil || pickUp == .needsAudio || pickUp == .audioRequestFailed
        || isWaitingForAudio
    else { return }
    cancelAudioWait()
    pendingPickUp = nil
    if pickUp == .needsAudio || pickUp == .audioRequestFailed || isWaitingForAudio {
      pickUp = nil
    }
  }

  func cancelAudioWait() {
    audioWaitTask?.cancel()
    audioWaitTask = nil
    didRequestAudio = false
    audioReadyInBackground = false
  }

  /// Holds an action whose audio arrived in the background until the app returns.
  func audioWaitDidChangeLifecycle(isBackground: Bool) {
    isInBackground = isBackground
    guard isBackground == false, audioReadyInBackground, let action = pendingPickUp else { return }
    audioReadyInBackground = false
    runAfterAudio(action)
  }

  private var isWaitingForAudio: Bool {
    if case .waitingForAudio = pickUp { return true }
    return false
  }

  /// One status of the wait. True once the wait is over.
  private func advanceAudioWait(_ action: ReaderPickUpAction, need: ReaderAudioNeed) async -> Bool {
    switch need {
    case .ready:
      await pickUpDependencies?.audio.awaitLocalAudio(itemID: itemID)
      guard Task.isCancelled == false, didClose == false, pendingPickUp == action else {
        return true
      }
      audioWaitTask = nil
      didRequestAudio = false
      if isInBackground {
        audioReadyInBackground = true
        return true
      }
      guard state == .reading else { return true }
      pendingPickUp = nil
      pickUp = nil
      await run(action)
      return true
    case .absent:
      // A requested row may not have appeared yet; only an unrequested one asks.
      pickUp = didRequestAudio ? .waitingForAudio(.queued) : .needsAudio
    case .waiting(let status), .stalled(let status):
      pickUp = .waitingForAudio(status)
    }
    return false
  }

  private func runAfterAudio(_ action: ReaderPickUpAction) {
    guard state == .reading, didClose == false, pendingPickUp == action else { return }
    pendingPickUp = nil
    pickUp = nil
    start(action)
  }
}
