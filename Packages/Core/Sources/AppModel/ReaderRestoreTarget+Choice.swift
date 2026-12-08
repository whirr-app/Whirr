import Foundation
import ReaderCore

extension ReaderRestoreTarget {
  /// Where a stored progress row reopens the book: this device's
  /// own position first, else a server CFI that parses, else the whole-book fraction. Nil when the
  /// row holds none of them.
  public static func choose(
    readingPositionJSON: String?, ebookProgress: Double?, ebookLocation: String?
  ) -> ReaderRestoreTarget? {
    if let readingPositionJSON,
      let position = try? JSONDecoder().decode(
        ReadingPosition.self, from: Data(readingPositionJSON.utf8))
    {
      return .position(position)
    }
    if let ebookLocation, EPUBCFI(parsing: ebookLocation) != nil {
      return .serverLocation(cfi: ebookLocation, totalProgression: ebookProgress)
    }
    return ebookProgress.map(ReaderRestoreTarget.totalProgression)
  }
}
