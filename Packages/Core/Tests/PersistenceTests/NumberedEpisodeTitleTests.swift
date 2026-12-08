import Testing

@testable import Persistence

/// A leading episode number moves out of the title so card titles spend their two lines on words,
/// while titles that merely start with a number keep it.
@Suite struct NumberedEpisodeTitleTests {
  // MARK: Stripped

  @Test(arguments: [
    ("247. Why Trump's Jensen Huang Rescue Will Backfire", "Why Trump's Jensen Huang Rescue Will Backfire", 247),
    ("336: Is it worth investing in... art?", "Is it worth investing in... art?", 336),
    ("247 - Spaced Hyphen", "Spaced Hyphen", 247),
    ("12 – En Dash", "En Dash", 12),
    ("12 | Pipe", "Pipe", 12),
    ("#2045 - A Guest", "A Guest", 2045),
    ("#12 Hash Without Separator", "Hash Without Separator", 12),
    ("Ep 12 – The Title", "The Title", 12),
    ("Ep. 12: The Title", "The Title", 12),
    ("EP12: Tight Marker", "Tight Marker", 12),
    ("Episode 5: The Title", "The Title", 5),
    ("episode 5 Marker Without Separator", "Marker Without Separator", 5),
    ("007. Leading Zeros", "Leading Zeros", 7),
    ("  247.   Padded", "Padded", 247),
    ("338.Chairman Mao: Birth of A Dictator", "Chairman Mao: Birth of A Dictator", 338),
  ])
  func stripsALeadingEpisodeNumber(raw: String, title: String, number: Int) {
    let numbered = NumberedEpisodeTitle(raw)
    #expect(numbered.title == title)
    #expect(numbered.number == number)
  }

  // MARK: Kept

  /// A number that is part of the title, a year, or a prefix with nothing after it stays put.
  @Test(arguments: [
    "1984 Revisited",
    "10 Things I Hate About Podcasts",
    "1.5 Million Reasons",
    "2024: The Year in Review",
    "1999 - The Year Everything Changed",
    "Epic 5: Not A Marker",
    "Title 247",
    "247.",
    "247.   ",
    "12345. Too Many Digits",
    "0. Zero Is Not An Episode",
    "247:Colon Without Space",
    "1-Up Without Space",
    "3.14159 Pi Day",
    "",
  ])
  func keepsTitlesThatOnlyStartWithANumber(raw: String) {
    let numbered = NumberedEpisodeTitle(raw)
    #expect(numbered.title == raw)
    #expect(numbered.number == nil)
  }

  // MARK: Stored number

  @Test func aMatchingStoredNumberStrips() {
    let numbered = NumberedEpisodeTitle("247. Title", storedNumber: 247)
    #expect(numbered == NumberedEpisodeTitle(title: "Title", number: 247))
  }

  /// The feed says this is a different episode, so the leading number means something else.
  @Test func aConflictingStoredNumberKeepsTheTitle() {
    let numbered = NumberedEpisodeTitle("247. Title", storedNumber: 246)
    #expect(numbered == NumberedEpisodeTitle(title: "247. Title", number: nil))
  }

  /// The year guard yields to a feed that numbers the episode the same.
  @Test func aMatchingStoredNumberOverridesTheYearGuard() {
    let numbered = NumberedEpisodeTitle("2024: Title", storedNumber: 2024)
    #expect(numbered == NumberedEpisodeTitle(title: "Title", number: 2024))
  }

  @Test func aStoredNumberAloneAddsNothing() {
    let numbered = NumberedEpisodeTitle("Why Trump's Jensen Huang Rescue", storedNumber: 247)
    #expect(numbered == NumberedEpisodeTitle(title: "Why Trump's Jensen Huang Rescue", number: nil))
  }

  /// ABS stores the number as text; anything that is not a positive integer is no number.
  @Test(arguments: [
    ("247", "Title", 247 as Int?),
    (" 247 ", "Title", 247),
    ("246", "247. Title", nil),
    ("abc", "Title", 247),
    ("0", "Title", 247),
  ])
  func readsTheStoredNumberFromText(stored: String, title: String, number: Int?) {
    let numbered = NumberedEpisodeTitle("247. Title", storedNumberText: stored)
    #expect(numbered.title == title)
    #expect(numbered.number == number)
  }

  @Test func absentStoredTextBehavesAsNoNumber() {
    #expect(NumberedEpisodeTitle("247. Title", storedNumberText: nil) == NumberedEpisodeTitle("247. Title"))
  }
}
