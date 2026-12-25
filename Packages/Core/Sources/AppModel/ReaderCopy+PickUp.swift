import Persistence

/// Pick-up's copy.
extension ReaderCopy {
  public static let readFromHere = "Read from Here"
  public static let listenFromHere = "Listen from Here"
  public static let pickUpDownloadModel = "Download"
  public static let pickUpDismiss = "OK"
  public static let pickUpGoThere = "Go There"
  public static let pickUpOfferSettingHeader = "Books with Audio"
  public static let pickUpOfferSetting = "Offer to Continue Where You Left Off"
  public static let pickUpOfferSettingFooter =
    "Opening a book you last listened to on this device offers to jump to where the audio stopped; playing a book you last read offers to start where you stopped reading."
  public static let listenOfferFromPage = "Jump to Your Page"
  public static let listenOfferResume = "Resume Listening"
  public static let listenOfferFinding = "Finding Your Place…"
  /// For a capsule too narrow for the full line, such as Listen beside Read on a phone.
  public static let listenOfferFindingNarrow = "Finding…"
  public static let listenOfferNotFound = "Couldn’t find your place in the audio."
  public static let listenOfferAlreadyPast =
    "You’ve already listened past where you stopped reading."
  public static let readOfferFromAudio = "Jump to Your Place"
  public static let readOfferResume = "Resume Reading"

  /// Play's dialog title, naming the gap when there is one to name. The
  /// gap is listening time, so the book, not the reader, is what is ahead.
  public static func listenOfferTitle(gap: Double?) -> String {
    gap.map { "Your book is \(FormatGap.phrase($0)) ahead." } ?? "Your book is ahead."
  }

  /// Read's dialog title, naming the gap when there is one.
  public static func readOfferTitle(gap: Double?) -> String {
    gap.map { "Your audio is \(FormatGap.phrase($0)) ahead." } ?? "Your audio is ahead."
  }

  /// The line shown over the page for `status`; `gap` names how far the audio is past the page
  /// on the offer.
  public static func pickUpMessage(_ status: ReaderPickUpStatus, gap: Double? = nil) -> String {
    switch status {
    case .finding(.readFromHere): "Finding your place in the book…"
    case .finding(.listenFromHere): "Finding this page in the audio…"
    case .notFound: "Couldn’t find your place in this edition."
    case .needsAsset:
      "Finding your place uses Apple’s English speech model, a one-time download."
    case .installingAsset: "Downloading the speech model…"
    case .noRecogniser: "This iPhone can’t transcribe English speech."
    case .failed: "Couldn’t listen to this book’s audio."
    case .offered:
      gap.map { "Your audio is \(FormatGap.phrase($0)) past this page." }
        ?? "Your audio is past this page."
    case .alreadyPast: "You’ve already read past where you stopped listening."
    case .needsAudio: "This needs the audiobook on this device."
    case .waitingForAudio(let status): audioWaitMessage(status)
    case .audioRequestFailed: "Couldn’t download the audiobook."
    }
  }

  public static let audioDialogTitle = "Download Audiobook?"
  public static let audioDialogConfirm = "Download Audiobook"
  public static let audioDialogCancel = "Cancel"
  public static let audioRetry = "Try Again"
  public static let audioStopWaiting = "Stop Waiting"

  /// The dialog's sentence for the action waiting on the audiobook.
  static func audioDialogMessage(for action: ReaderPickUpAction) -> String {
    switch action {
    case .listenFromHere:
      "To listen from this page, Whirr needs the audiobook on this device."
    case .readAlong:
      "To read along, Whirr needs the audiobook on this device."
    case .readFromHere, .readFromOffer, .readFromPlayhead:
      "To find where you’re listening, Whirr needs the audiobook on this device."
    }
  }

  /// The wait's line, naming the audiobook and the audio format's own status.
  static func audioWaitMessage(_ status: ItemDownloadStatus) -> String {
    switch status {
    case .downloading(let fraction):
      "Downloading the audiobook… \(Int((fraction * 100).rounded()))%"
    case .waitingForWiFi: "Audiobook waiting for Wi-Fi."
    case .paused: "Audiobook download paused."
    case .pausedAuth: "Audiobook download paused. Sign in to continue."
    case .interrupted: "Audiobook download interrupted."
    case .failed: "Audiobook download failed."
    case .queued, .notDownloaded, .deleting, .completed: "Waiting for the audiobook…"
    }
  }
}
