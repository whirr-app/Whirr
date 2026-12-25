import Foundation
import GRDB

/// The order a show page lists a native show's episodes in. Raw values match the
/// `rssFeedSettings.episodeSortOrder` column's `CHECK`; NULL there means the show's default.
public enum RSSEpisodeSortOrder: String, Codable, Sendable, Equatable, CaseIterable,
  DatabaseValueConvertible
{
  case newestFirst
  case oldestFirst

  /// What a show with no stored choice uses: a serial show reads from its first episode.
  public static func effective(stored: Self?, isSerial: Bool) -> Self {
    stored ?? (isSerial ? .oldestFirst : .newestFirst)
  }

  /// A stored string this build does not know (from a newer build) reads as no choice.
  public static func parse(_ rawValue: String?) -> Self? {
    rawValue.flatMap(Self.init(rawValue:))
  }
}

/// A native show's own declarations and sort, for the show page header and its episode list.
public struct PodcastShowFacts: Sendable, Equatable {
  /// The listener's stored choice; `nil` means the default for this show.
  public let storedSortOrder: RSSEpisodeSortOrder?
  /// The order the episode list is in now: the stored choice, else oldest first for a serial show
  /// and newest first otherwise.
  public let effectiveSortOrder: RSSEpisodeSortOrder
  /// The channel declares `itunes:type` `serial`.
  public let isSerial: Bool
  /// The channel's own `<link>`, an absolute HTTP(S) URL.
  public let websiteURL: URL?

  public init(storedSortOrder: RSSEpisodeSortOrder?, isSerial: Bool, websiteURL: URL?) {
    self.storedSortOrder = storedSortOrder
    self.effectiveSortOrder = .effective(stored: storedSortOrder, isSerial: isSerial)
    self.isSerial = isSerial
    self.websiteURL = websiteURL
  }
}
