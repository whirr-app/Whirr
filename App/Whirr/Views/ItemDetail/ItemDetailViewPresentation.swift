import AppModel
import DesignSystem
import Foundation
import Persistence
import SwiftUI

enum ItemDetailViewPresentation {
  nonisolated enum FinishedBadgeMotion: Equatable {
    case scaleAndFade
    case fadeOnly

    var transition: AnyTransition {
      switch self {
      case .scaleAndFade: .scale(scale: 0.6).combined(with: .opacity)
      case .fadeOnly: .opacity
      }
    }

    var animation: Animation? {
      switch self {
      case .scaleAndFade: .spring(response: 0.32, dampingFraction: 0.72)
      case .fadeOnly: .easeInOut(duration: 0.2)
      }
    }
  }

  nonisolated static func finishedBadgeMotion(reduceMotion: Bool) -> FinishedBadgeMotion {
    reduceMotion ? .fadeOnly : .scaleAndFade
  }

  static func controlKind(for status: ItemDownloadStatus) -> DownloadControlKind {
    switch status {
    case .notDownloaded: return .notDownloaded
    case .waitingForWiFi: return .waitingForWiFi
    case .queued: return .queued
    case .downloading: return .downloading
    case .paused: return .paused
    case .pausedAuth: return .pausedAuth
    case .interrupted: return .interrupted
    case .deleting: return .deleting
    case .failed: return .failed
    case .completed: return .completed
    }
  }

  /// The tap for a download-control change the listener asked for: start, pause, resume or
  /// remove. Queue progress, completion, interruption and automatic retries happen on their own, so
  /// they stay silent. Removal fires when the control leaves a held state, and the later
  /// `deleting → notDownloaded` step is quiet, so one removal taps once.
  static func downloadHaptic(
    from old: DownloadControlKind, to new: DownloadControlKind
  ) -> SensoryFeedback? {
    let started: Set<DownloadControlKind> = [.waitingForWiFi, .queued, .downloading]
    let held: Set<DownloadControlKind> = [
      .waitingForWiFi, .queued, .downloading, .paused, .pausedAuth, .interrupted, .failed,
      .completed,
    ]
    let felt: Bool =
      switch (old, new) {
      case (.notDownloaded, let new): started.contains(new)
      case (.downloading, .paused): true
      case (.paused, let new): started.contains(new)
      case (let old, .deleting), (let old, .notDownloaded): held.contains(old)
      default: false
      }
    return felt ? ItemActionHaptics.mutation : nil
  }

  static func progressFraction(for status: ItemDownloadStatus) -> Double? {
    if case .downloading(let fraction) = status { return fraction }
    return nil
  }

  static func primaryActionHint(for kind: DownloadControlKind) -> String {
    switch kind {
    case .notDownloaded: return "Starts downloading this title for offline listening."
    case .waitingForWiFi, .queued: return "Cancels this download."
    case .downloading: return "Pauses this download."
    case .paused, .interrupted, .failed: return "Resumes this download."
    case .pausedAuth: return "Sign in again to resume this download."
    case .deleting: return ""
    case .completed: return "Removes the downloaded file from this device."
    }
  }

  static func secondaryActionLabel(for kind: DownloadControlKind) -> String? {
    switch kind {
    case .downloading, .paused, .pausedAuth, .interrupted, .failed: return "Remove"
    case .notDownloaded, .waitingForWiFi, .queued, .deleting, .completed: return nil
    }
  }

  /// Built once: the hero and the Details section both format the same duration on every body
  /// evaluation, and `DateComponentsFormatter` is expensive to construct.
  private static let durationFormatter: DateComponentsFormatter = {
    let formatter = DateComponentsFormatter()
    formatter.allowedUnits = [.hour, .minute]
    formatter.unitsStyle = .abbreviated
    return formatter
  }()

  /// Rounded to the nearest minute, as `ItemDetailPlayButtonPresentation.remainingLabel` is: the
  /// formatter alone drops the leftover seconds, so the two disagreed on short titles.
  static func formattedDuration(_ seconds: Double) -> String {
    durationFormatter.string(from: (seconds / 60).rounded() * 60) ?? ""
  }
}

extension ItemDetailViewPresentation {
  /// Which of the screen's states is showing; the page crossfades when this changes. It names the
  /// state, not the item, so a sync updating the loaded item never dissolves the page.
  enum ContentPhase: Hashable {
    case loading
    case notFound
    case loaded
  }

  static func contentPhase(for state: ItemDetailModel.State) -> ContentPhase {
    switch state {
    case .loading: .loading
    case .notFound: .notFound
    case .loaded: .loaded
    }
  }

  /// What the page knows about each medium of a title with audio and an ebook, for its overflow
  /// menu's per-medium resets. Reading is known only once the reader state has resolved: a title
  /// still downloading or unavailable answers `nil`, which offers that reset.
  static func mediumProgress(
    listeningSeconds: Double, readAffordance: ReadAffordanceState
  ) -> (listening: Bool?, reading: Bool?) {
    let reading: Bool? =
      switch readAffordance {
      case .continueReading: true
      case .read: false
      case .none, .downloading, .advertisedButUnavailable, .protected: nil
      }
    return (listeningSeconds > 0, reading)
  }
}
