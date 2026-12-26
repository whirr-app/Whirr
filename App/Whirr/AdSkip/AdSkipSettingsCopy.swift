import AppModel
import UIKit

/// Copy for the Reduce Ads setting. It sets expectations from the evidence: fewer ads, not none,
/// and never a promise that only ads are skipped.
enum AdSkipSettingsCopy {
  private static let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
  static let title = "Reduce Ads"
  static let on = "On"
  static let off = "Off"
  static let rowSummary = "Skips ads in downloaded episodes"
  static let playSound = "Play Sound When Skipping"
  static let soundHint = "Play a short chime when Whirr skips an ad break."
  static let onlyWhileCharging = "Only While Charging"
  static let transcribeOvernight = "Transcribe Overnight"

  static let introduction =
    "Whirr automatically skips ads it recognises in downloaded English episodes."
  static let backgroundChecks = "Background Checks"
  static let chargingHint = "Save battery by delaying ad checks."
  static let overnightHint = "Find more host-read ads while your \(device) is plugged in."
  static let privacy = "All analysis happens on this \(device)."
  static let about = "About Reduce Ads"
  static let undoTip = "Skipped something you wanted to hear? Tap Undo in the player."

  // First-time setup keeps its own consent and switch explanations.
  static let onlyWhileChargingDetail = "Saves battery; ads are found later."
  static let transcribeOvernightDetail = "Also catches host-read sponsors."
  static let privacyFootnote =
    "Uses Apple’s English speech model, downloaded on Wi-Fi. Everything runs on this \(device)."

  static let whatToExpect = "What to Expect"
  static let fewerAdsTitle = "Fewer ads, not none"
  static let fewerAdsDetail = "Whirr skips familiar ads. New ads and host-read messages may still play."
  static let learnsTitle = "Learns with every download"
  static let learnsDetail = "Whirr learns to recognise ads that repeat across episodes of a show."
  static let downloadedOnlyTitle = "Downloaded English episodes only"
  static let downloadedOnlyDetail =
    "Streams aren’t checked. Turn on Download New Episodes in Settings › Podcasts."
  /// The limits both the setup sheet and the Reduce Ads page state, in this order. The sheet
  /// shows the titles only.
  static let limitRows: [(title: String, detail: String?, systemImage: String)] = [
    (fewerAdsTitle, fewerAdsDetail, "minus.circle"),
    (learnsTitle, learnsDetail, "arrow.triangle.2.circlepath"),
    (downloadedOnlyTitle, downloadedOnlyDetail, "arrow.down.circle"),
  ]

  static let howItWorks = "How It Works"
  static let howItWorksRows: [(title: String, detail: String?, systemImage: String)] = [
    (
      "Recognising ads",
      "Whirr compares audio across episodes. Apple’s speech model helps identify ads in repeated sections on this \(device).",
      "waveform"
    ),
    (
      transcribeOvernight,
      "Full transcripts help find host-read ads. While plugged in, Whirr can transcribe about six hours of audio a night.",
      "moon"
    ),
  ]

  static let correctASkip = "Correct a Skip"
  static let correctionRows: [(title: String, detail: String?, systemImage: String)] = [
    ("Missed an ad?", "Mark the section as an ad in the episode transcript.", "megaphone"),
    (
      "Skipped part of the show?",
      "Tap Undo in the player or Not an ad in the transcript. Whirr will remember your correction.",
      "arrow.uturn.backward"
    ),
  ]

  static let downloadTitle = "Download the English speech model?"
  static let downloadMessage =
    "Reduce Ads transcribes episodes on this \(device) with Apple’s speech model. Nothing else is "
    + "sent or received."
  static let downloadOnWiFi = "Download on Wi-Fi"
  static let downloadNow = "Download Now"
  static let download = "Download Speech Model"
  static let cancel = "Cancel"
  static let waitingForWiFi = "Waiting for Wi-Fi…"
  static let downloading = "Downloading speech model…"
  static let failed = "The speech model could not be downloaded."
  static let retry = "Try Again"
  static let forget = "Forget Learned Ads"
  static let forgetTitle = "Forget learned ads?"
  static let forgetMessage =
    "Ads already heard will be skipped again only after they are heard in another episode. Skips you undid are "
    + "forgotten too. Restoring an older backup brings learned ads back."
}

/// The progress line on the Reduce Ads page.
enum AdSkipProgressCopy {
  struct Status: Equatable {
    var title: String
    var detail: String?
    var isComplete = false
  }

  nonisolated static func status(
    for progress: AdSkipProgress, pauseReason: AdSkipPauseReason? = nil
  ) -> Status {
    guard progress.total > 0 else {
      return Status(title: "Download an English episode to get started.", detail: nil)
    }
    if progress.activity == .idle, progress.analysed == progress.total,
      progress.retrying == 0, progress.unanalysable == 0
    {
      let title = progress.total == 1 ? "1 episode checked" : "All \(progress.total) episodes checked"
      return Status(title: title, detail: nil, isComplete: true)
    }
    let noun = progress.total == 1 ? "episode" : "episodes"
    var details: [String] = []
    switch progress.activity {
    case .analysing: details.append(progress.remaining > 0 ? "Analysing…" : checkingDetail)
    case .paused: details.append(pausedDetail(pauseReason))
    case .idle: break
    }
    if progress.retrying > 0 {
      details.append("\(progress.retrying) will be tried again later")
    }
    if progress.unanalysable > 0 {
      details.append("\(progress.unanalysable) couldn’t be analysed")
    }
    return Status(
      title: "\(progress.analysed) of \(progress.total) \(noun) analysed",
      detail: details.isEmpty ? nil : details.joined(separator: "\n"))
  }

  nonisolated static func transcription(_ downloads: TranscribedDownloads?) -> String? {
    guard let downloads, downloads.total > 0 else { return nil }
    let noun = downloads.total == 1 ? "episode" : "episodes"
    return "\(downloads.transcribed) of \(downloads.total) \(noun) transcribed"
  }
}

extension AdSkipProgressCopy {
  /// Every episode counts, but some still have stretches to transcribe: a later download made
  /// more of their audio recur, or a newly learned ad did.
  nonisolated static let checkingDetail = "Checking for more ads…"

  /// Without a reason the conditions allow analysis, so the pause is the coordinator's own: the
  /// speech model is still to arrive, or a background run ran out of time.
  nonisolated static func pausedDetail(_ reason: AdSkipPauseReason?) -> String {
    guard let reason else { return "Paused" }
    return AdSkipWaitPresentation.settingsDetail(reason)
  }
}

extension AdSkipSettingsCopy {
  /// The detail line on the root Settings row: one short line saying what the feature is doing
  /// now, so its background cost is visible without opening the page. Off, or on with nothing yet
  /// heard from the coordinator, it says what the feature is.
  static func rowDetail(
    isEnabled: Bool, asset: AdSkipSettingsModel.Asset, progress: AdSkipProgress?,
    pauseReason: AdSkipPauseReason?
  ) -> String {
    guard isEnabled else { return rowSummary }
    switch asset {
    case .notInstalled: return "Speech model needed"
    case .waitingForWiFi: return waitingForWiFi
    case .downloading: return downloading
    case .failed: return "Speech model download failed"
    case .checking, .unavailable, .installed: break
    }
    guard let progress else { return rowSummary }
    guard progress.total > 0 else { return "No downloaded episodes to analyse" }
    let count = "\(progress.analysed) of \(progress.total) episodes"
    switch progress.activity {
    case .analysing:
      return progress.remaining > 0 ? "Analysing \(count)" : "Checking \(count) for more ads"
    case .paused:
      if let pauseReason { return AdSkipProgressCopy.pausedDetail(pauseReason) }
      return "Paused after \(count)"
    case .idle:
      let noun = progress.total == 1 ? "episode" : "episodes"
      return "\(progress.analysed) of \(progress.total) \(noun) analysed"
    }
  }
}
