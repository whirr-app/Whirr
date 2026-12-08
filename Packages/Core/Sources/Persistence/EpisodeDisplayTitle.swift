/// The two display lines for a podcast episode: the episode's own title over the show's title.
///
/// One value so every surface that names an episode agrees. The lock screen and CarPlay draw the
/// primary line as the title and the secondary as the subtitle; the bookmark row projects the same
/// pair as `title`/`author`. Deriving either line separately is how the two copies drifted apart.
///
/// `primary` is the title without its leading episode number; the number is `episodeNumber`, and the
/// caller shows it with the show line (`PodcastCopy.numbered(secondary, episodeNumber:)`), since
/// Persistence cannot see AppModel's copy. `rawPrimary` keeps the title as stored, for a projection
/// that is identity or input to another display rule rather than text drawn directly.
///
/// A non-episode item (an audiobook) keeps its own title and author and never uses this value.
public struct EpisodeDisplayTitle: Sendable, Equatable {
  /// The episode's own title without its leading number, or the show's title when the episode
  /// carries none. A blank title is absent, not a title worth drawing.
  public let primary: String
  /// The title as stored (or the show's title for a blank one), number included.
  public let rawPrimary: String
  /// The show's title: the item that owns the episode.
  public let secondary: String
  /// The number lifted out of the episode's title; nil when nothing was stripped, including when
  /// the title fell back to the show's.
  public let episodeNumber: Int?

  /// `storedEpisodeNumber` is the feed's own number when the source row has one; it settles
  /// whether a leading number is the episode's.
  public init(episodeTitle: String?, showTitle: String, storedEpisodeNumber: Int? = nil) {
    secondary = showTitle
    guard let episodeTitle, episodeTitle.isEmpty == false else {
      primary = showTitle
      rawPrimary = showTitle
      episodeNumber = nil
      return
    }
    let numbered = NumberedEpisodeTitle(episodeTitle, storedNumber: storedEpisodeNumber)
    primary = numbered.title
    rawPrimary = episodeTitle
    episodeNumber = numbered.number
  }

  /// ABS stores `episodeNumber` as text.
  public init(episodeTitle: String?, showTitle: String, storedEpisodeNumberText: String?) {
    let stored = storedEpisodeNumberText.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    self.init(episodeTitle: episodeTitle, showTitle: showTitle, storedEpisodeNumber: stored)
  }
}
