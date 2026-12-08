/// Read-along's copy.
extension ReaderCopy {
  public static let readAlong = "Read Along"
  public static let readAlongResume = "Resume Following"
  public static let readAlongFindAgain = "Find It Again"
  public static let readAlongStop = "Stop Following"
  public static let readAlongPlay = "Play"
  public static let readAlongPause = "Pause"

  /// The line over the pill for `status`, or nil when following needs no words.
  public static func readAlongMessage(_ status: ReadAlongStatus) -> String? {
    switch status {
    case .starting: "Finding the audio’s place in the book…"
    case .following: nil
    case .pausedByUser: "Following paused."
    case .lost: "Lost your place in the text."
    // The same words Pick Up uses for a book that never matches.
    case .notFound: "Couldn’t find your place in this edition."
    case .audioChanged: "Playing another book."
    case .tooHot: "Stopped following: iPhone is too warm."
    case .failed: "Couldn’t listen to this book’s audio."
    }
  }

}
