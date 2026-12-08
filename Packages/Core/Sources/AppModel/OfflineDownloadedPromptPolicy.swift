/// The screen's conditions on the offline prompt, over the model's `isOffered`.
public enum OfflineDownloadedPromptPolicy {
  /// Withheld in Collections (which ignores Downloaded), during selection (which owns the top of
  /// the list), and unless a completed download is known to exist (an offer that leads to an empty
  /// list helps nobody).
  public static func isVisible(
    isOffered: Bool, appliesCategoriesOnly: Bool, isSelecting: Bool, hasCompletedDownload: Bool?
  ) -> Bool {
    isOffered && appliesCategoriesOnly == false && isSelecting == false
      && hasCompletedDownload == true
  }
}

/// The offline prompt's words, kept out of the view like `ConnectivityStatusCopy`.
public enum OfflineDownloadedPromptCopy {
  /// Short enough for one line beside the button at the largest standard text size. The toolbar
  /// indicator already shows the offline glyph, so the prompt carries none.
  public static let message = "You're offline"
  public static let actionTitle = "Show Downloaded"
  public static let dismissLabel = "Dismiss"
}
