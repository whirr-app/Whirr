import AppIntents
import Foundation
import WidgetProtocol

// Compiled into Whirr and WhirrWidgetsExtension, so it may import only frameworks and the
// extension's own package products. Every `perform()` hands off to `SiriPlaybackIntentPerformer`,
// defined per target: the app's runs the account router; the extension's refuses, as the system
// performs these intents in the app process. Unlike a launch-time hook, it cannot be missing.

/// What an intent asks the app to do. Payload-free apart from the finite sleep-timer choice, the
/// widget tokens, and a bookmark title the listener supplied.
nonisolated enum SiriPlaybackIntentAction: Sendable, Equatable {
  case resume
  case pause
  case skipForward
  case skipBack
  case setSleepTimer(SiriSleepTimerDuration)
  /// A length of the listener's own from Shortcuts, in whole minutes; always positive.
  case setSleepTimerMinutes(Int)
  case extendSleepTimer
  /// The ended sleep-timer activity's Resume: the timer that stopped playback, then play.
  case resumeEndedSleepTimer
  /// The ended sleep-timer activity's Dismiss.
  case dismissEndedSleepTimer
  /// A widget row's opaque token, resolved by the app's own token map, never a server ID.
  case playWidgetItem(token: String)
  /// A smart list widget row's token: starts that list's run from the row's episode.
  case playSmartListItem(token: String)
  case nextChapter
  case previousChapter
  /// A nil title takes the player's default, the current chapter's name.
  case addBookmark(title: String?)
}

/// Payload-free App Intents copy. Core returns only these finite availability states, so no
/// private playback metadata can cross into a Siri error or dialog accidentally.
nonisolated enum SiriPlaybackIntentResponse: Equatable {
  case resuming
  case paused
  case skippedForward
  case skippedBack
  case sleepTimerSet(SiriSleepTimerDuration)
  case sleepTimerSetMinutes(Int)
  case sleepTimerCancelled
  case sleepTimerExtended
  case accountUnavailable
  case noBookmark
  case noActivePlayback
  case noChapters
  case startFailed
  case itemUnavailable
  case noSleepTimer
  case movedToNextChapter
  case movedToPreviousChapter
  case bookmarkAdded
  case noNextChapter
  case notBookmarkable
  case alreadyBookmarked
  case bookmarkFailed

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .resuming: "Resuming playback."
    case .paused: "Playback paused."
    case .skippedForward: "Skipped forward."
    case .skippedBack: "Skipped back."
    case .sleepTimerSet(let duration):
      switch duration {
      case .off: "Sleep timer cancelled."
      case .fifteenMinutes: "Sleep timer set for 15 minutes."
      case .thirtyMinutes: "Sleep timer set for 30 minutes."
      case .fortyFiveMinutes: "Sleep timer set for 45 minutes."
      case .sixtyMinutes: "Sleep timer set for 60 minutes."
      case .endOfChapter: "Playback will stop at the end of the chapter."
      case .endOfEpisode: "Playback will stop at the end of the episode or book."
      case .afterTwoChapters: "Playback will stop after 2 chapters."
      case .afterThreeChapters: "Playback will stop after 3 chapters."
      }
    case .sleepTimerSetMinutes(let minutes): "Sleep timer set for \(minutes) minutes."
    case .sleepTimerCancelled: "Sleep timer cancelled."
    case .sleepTimerExtended: "Sleep timer extended by 15 minutes."
    case .accountUnavailable: "Sign in to Whirr, then try again."
    case .noBookmark: "There’s no recent playback yet."
    case .noActivePlayback: "Nothing is playing."
    case .noChapters: "The current item has no chapters."
    case .startFailed: "Playback couldn’t start. Check your connection and try again."
    case .itemUnavailable: "That title isn’t available."
    case .noSleepTimer: "No sleep timer is running."
    case .movedToNextChapter: "Moved to the next chapter."
    case .movedToPreviousChapter: "Moved to the previous chapter."
    // No position or title: the confirmation may be spoken aloud on a locked device.
    case .bookmarkAdded: "Bookmark added."
    case .noNextChapter: "This is the last chapter."
    case .notBookmarkable: "Only audiobooks can be bookmarked."
    case .alreadyBookmarked: "There’s already a bookmark here."
    case .bookmarkFailed: "Couldn’t save the bookmark."
    }
  }

  func throwIfUnavailable() throws {
    switch self {
    case .resuming, .paused, .skippedForward, .skippedBack, .sleepTimerSet(_),
      .sleepTimerSetMinutes(_), .sleepTimerCancelled, .sleepTimerExtended, .movedToNextChapter, .movedToPreviousChapter,
      .bookmarkAdded:
      return
    case .accountUnavailable, .noBookmark, .noActivePlayback, .noChapters, .startFailed,
      .itemUnavailable, .noSleepTimer, .noNextChapter, .notBookmarkable, .alreadyBookmarked,
      .bookmarkFailed:
      throw SiriPlaybackIntentError(response: self)
    }
  }
}

/// A localizable thrown error lets successful transport controls return without spoken dialogue,
/// while Siri and Shortcuts still get a short, actionable explanation for every unavailable path.
nonisolated private struct SiriPlaybackIntentError: Error, CustomLocalizedStringResourceConvertible {
  let response: SiriPlaybackIntentResponse

  var localizedStringResource: LocalizedStringResource { response.localizedStringResource }
}

/// Every action directly conforms to `AudioPlaybackIntent`, so the system can avoid interrupting
/// the audio it controls. The explicit background/lock policy is repeated on each action because
/// App Intent policy is per intent: these controls expose no title, author, account, server,
/// library, or position and mirror the controls already available on the lock screen.
struct ResumeListeningIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "resume-listening"
  static let title: LocalizedStringResource = "Resume Listening"
  static let description = IntentDescription(
    "Resume the most recent playback in Whirr.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.resume).throwIfUnavailable()
    return .result()
  }
}

struct PausePlaybackIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "pause-playback"
  static let title: LocalizedStringResource = "Pause Playback"
  static let description = IntentDescription("Pause Whirr playback.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.pause).throwIfUnavailable()
    return .result()
  }
}

struct SkipForwardIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "skip-forward"
  static let title: LocalizedStringResource = "Skip Forward"
  static let description = IntentDescription(
    "Skip forward by the interval selected in Whirr settings.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.skipForward).throwIfUnavailable()
    return .result()
  }
}

struct SkipBackIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "skip-back"
  static let title: LocalizedStringResource = "Skip Back"
  static let description = IntentDescription(
    "Skip back by the interval selected in Whirr settings.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.skipBack).throwIfUnavailable()
    return .result()
  }
}

struct NextChapterIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "next-chapter"
  static let title: LocalizedStringResource = "Next Chapter"
  static let description = IntentDescription("Skip to the start of the next chapter.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.nextChapter).throwIfUnavailable()
    return .result()
  }
}

/// Behaves as the player's button: more than a few seconds into a chapter, it restarts it.
struct PreviousChapterIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "previous-chapter"
  static let title: LocalizedStringResource = "Previous Chapter"
  static let description = IntentDescription(
    "Go back to the start of this chapter, or to the previous one if this one has just begun.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.previousChapter).throwIfUnavailable()
    return .result()
  }
}

/// Saves an Audiobookshelf bookmark at the playhead, as the player's Add Bookmark does. An
/// `AudioPlaybackIntent` so asking mid-chapter never interrupts the audio it marks. The title is
/// the listener's own; neither it nor the position is spoken back.
struct AddBookmarkIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "add-bookmark"
  static let title: LocalizedStringResource = "Add Bookmark"
  static let description = IntentDescription(
    "Bookmark the current position in the audiobook that’s playing in Whirr.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  @Parameter(
    title: "Title",
    description: "The bookmark’s name. Leave empty to use the current chapter’s name.")
  var title: String?

  static var parameterSummary: some ParameterSummary {
    Summary("Add a bookmark titled \(\.$title)")
  }

  init() {}

  init(title: String?) {
    self.title = title
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let response = await SiriPlaybackIntentPerformer.perform(.addBookmark(title: title))
    try response.throwIfUnavailable()
    return .result(dialog: IntentDialog(response.localizedStringResource))
  }
}

enum SiriSleepTimerDuration: String, AppEnum, CaseIterable {
  case off
  case fifteenMinutes = "15-minutes"
  case thirtyMinutes = "30-minutes"
  case fortyFiveMinutes = "45-minutes"
  case sixtyMinutes = "60-minutes"
  case endOfChapter = "end-of-chapter"
  // Raw values are what saved shortcuts and controls store: never change one.
  case endOfEpisode = "end-of-episode"
  case afterTwoChapters = "after-2-chapters"
  case afterThreeChapters = "after-3-chapters"

  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Sleep Timer Duration")
  static let caseDisplayRepresentations: [SiriSleepTimerDuration: DisplayRepresentation] = [
    .off: DisplayRepresentation(
      title: "Off", synonyms: ["Cancel", "No timer"]),
    .fifteenMinutes: DisplayRepresentation(
      title: "15 minutes", synonyms: ["Fifteen minutes"]),
    .thirtyMinutes: DisplayRepresentation(
      title: "30 minutes", synonyms: ["Thirty minutes", "Half an hour"]),
    .fortyFiveMinutes: DisplayRepresentation(
      title: "45 minutes", synonyms: ["Forty-five minutes"]),
    .sixtyMinutes: DisplayRepresentation(
      title: "60 minutes", synonyms: ["Sixty minutes", "One hour"]),
    .endOfChapter: DisplayRepresentation(
      title: "End of Chapter", synonyms: ["The end of this chapter"]),
    .endOfEpisode: DisplayRepresentation(
      title: "End of Episode", synonyms: ["The end of this episode", "End of book"]),
    .afterTwoChapters: DisplayRepresentation(
      title: "After 2 Chapters", synonyms: ["Two chapters"]),
    .afterThreeChapters: DisplayRepresentation(
      title: "After 3 Chapters", synonyms: ["Three chapters"]),
  ]

  /// The response for a performed request: the duration actually set, or the cancellation.
  var successResponse: SiriPlaybackIntentResponse {
    self == .off ? .sleepTimerCancelled : .sleepTimerSet(self)
  }
}

struct SetSleepTimerIntent: AudioPlaybackIntent {
  static let persistentIdentifier = "set-sleep-timer"
  static let title: LocalizedStringResource = "Set Sleep Timer"
  static let description = IntentDescription("Set or cancel Whirr’s playback sleep timer.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  @Parameter(
    title: "Duration",
    description: "When playback should stop.",
    default: .thirtyMinutes,
    requestValueDialog: "For how long?"
  )
  var duration: SiriSleepTimerDuration

  /// A length of the listener's own, for Shortcuts; no spoken phrase asks for it.
  @Parameter(
    title: "Minutes",
    description: "Stop after this many minutes of listening instead of the duration above."
  )
  var minutes: Int?

  static var parameterSummary: some ParameterSummary {
    Summary("Set the sleep timer to \(\.$duration)") {
      \.$minutes
    }
  }

  /// Minutes win when given: a shortcut that fills them in means them.
  static func action(duration: SiriSleepTimerDuration, minutes: Int?) -> SiriPlaybackIntentAction {
    guard let minutes, minutes > 0 else { return .setSleepTimer(duration) }
    return .setSleepTimerMinutes(minutes)
  }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let response = await SiriPlaybackIntentPerformer.perform(
      Self.action(duration: duration, minutes: minutes))
    try response.throwIfUnavailable()
    return .result(dialog: IntentDialog(response.localizedStringResource))
  }
}

/// The Sleep control's action. A `LiveActivityIntent` may start the sleep-timer Live Activity from
/// the background; Siri keeps `SetSleepTimerIntent`. Not discoverable: it exists for the control,
/// which offers the same finite choices.
struct StartSleepTimerIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Start Sleep Timer"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  @Parameter(title: "Duration", default: .thirtyMinutes)
  var duration: SiriSleepTimerDuration

  init() {}

  init(duration: SiriSleepTimerDuration) {
    self.duration = duration
  }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.setSleepTimer(duration)).throwIfUnavailable()
    return .result()
  }
}

/// The sleep-timer Live Activity's +15 button. PlayerCore extends a countdown only.
struct ExtendSleepTimerIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Extend Sleep Timer"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  /// Matches the "Sleep timer extended by 15 minutes." confirmation. The one extension amount:
  /// the player menu's Add 15 Minutes reads it too.
  static let extensionSeconds: Double = 15 * 60

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.extendSleepTimer).throwIfUnavailable()
    return .result()
  }
}

/// The sleep-timer Live Activity's Cancel button, and the Cancel Sleep Timer App Shortcut. A
/// `LiveActivityIntent` so it can end the activity from the background; discoverable for Siri.
/// It keeps the default, type-name persistent identifier that running activities already hold.
struct CancelSleepTimerIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Cancel Sleep Timer"
  static let description = IntentDescription("Turn off Whirr’s playback sleep timer.")
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult & ProvidesDialog {
    let response = await SiriPlaybackIntentPerformer.perform(.setSleepTimer(.off))
    try response.throwIfUnavailable()
    return .result(dialog: IntentDialog(response.localizedStringResource))
  }
}

/// The ended sleep-timer Live Activity's Resume button: plays again with the timer that stopped
/// playback. Also an `AudioPlaybackIntent`, so the system may start audio for it while the app is
/// suspended, as it does for `SetPlayingIntent`.
struct ResumeSleepTimerIntent: LiveActivityIntent, AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Resume with Sleep Timer"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.resumeEndedSleepTimer).throwIfUnavailable()
    return .result()
  }
}

/// The ended sleep-timer Live Activity's Dismiss button.
struct DismissSleepTimerIntent: LiveActivityIntent {
  static let title: LocalizedStringResource = "Dismiss Sleep Timer"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  func perform() async throws -> some IntentResult {
    _ = await SiriPlaybackIntentPerformer.perform(.dismissEndedSleepTimer)
    return .result()
  }
}

/// A widget row's play button. The token is the row's opaque handle from the widget snapshot; the
/// app resolves it through its private token map, so an unknown, stale or other-account token is
/// refused as unavailable rather than guessed at.
struct PlayWidgetItemIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Play Item"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  @Parameter(title: "Item")
  var token: String

  init() {}

  init(token: String) {
    self.token = token
  }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.playWidgetItem(token: token)).throwIfUnavailable()
    return .result()
  }
}

/// The Play or Pause control's toggle. A control's toggle must be a `SetValueIntent`; this one is
/// also an `AudioPlaybackIntent`, so the system performs it in the app, where it starts or pauses
/// as Resume and Pause do. The control reads the toggle's current value from the widget snapshot,
/// the extension's only view of the player.
struct SetPlayingIntent: SetValueIntent, AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Play or Pause"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  @Parameter(title: "Playing")
  var value: Bool

  init() {}

  init(value: Bool) {
    self.value = value
  }

  static func action(playing: Bool) -> SiriPlaybackIntentAction {
    playing ? .resume : .pause
  }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(Self.action(playing: value)).throwIfUnavailable()
    return .result()
  }
}

/// A smart list widget row's play button. Like `PlayWidgetItemIntent` the token is opaque and
/// resolved by the app's token map, but a list row's entry also names its list, so the episode
/// starts that list's run, as Play on the list's screen does. A shelf row's token is refused.
struct PlaySmartListItemIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Play from Smart List"
  static let isDiscoverable = false
  nonisolated static var supportedModes: IntentModes { .background }
  nonisolated static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }

  @Parameter(title: "Episode")
  var token: String

  init() {}

  init(token: String) {
    self.token = token
  }

  func perform() async throws -> some IntentResult {
    try await SiriPlaybackIntentPerformer.perform(.playSmartListItem(token: token)).throwIfUnavailable()
    return .result()
  }
}

/// The smart list widget's configuration: which list it shows. `nil` until the listener picks one,
/// when the widget shows the first list.
struct SmartListWidgetIntent: WidgetConfigurationIntent {
  /// The widget's kind, here so the app can pick its configurations out of WidgetKit's.
  static let widgetKind = "com.remoteconcern.whirr.widget.smartList"
  static let title: LocalizedStringResource = "Smart List"
  static let description = IntentDescription("Choose the smart list this widget shows.")

  @Parameter(title: "List")
  var list: SmartListEntity?

  init() {}

  init(list: SmartListEntity?) {
    self.list = list
  }
}

/// A smart list as the widget picker offers it. The id is the list's device-local row id as
/// canonical decimal (`WidgetSmartListID`): stable across publications and account bindings, and
/// not a server identifier. Names come from the published list
/// file; nothing here opens the database, so the picker works in the extension.
struct SmartListEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Smart List"
  static let defaultQuery = SmartListEntityQuery()

  let id: String
  let name: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SmartListEntityQuery: EntityQuery {
  /// The App Group reader; a test passes one over a temporary container.
  var reader: WidgetSmartListsReader = .production

  init() {}

  init(reader: WidgetSmartListsReader) {
    self.reader = reader
  }

  func entities(for identifiers: [String]) async throws -> [SmartListEntity] {
    let lists = published
    return identifiers.compactMap { identifier in
      lists.first { $0.id == identifier }
    }
  }

  func suggestedEntities() async throws -> [SmartListEntity] {
    published
  }

  /// Display order; empty when signed out or nothing is published.
  var published: [SmartListEntity] {
    guard let file = reader.read(), file.accountStamp != nil else { return [] }
    return file.lists.map { SmartListEntity(id: WidgetSmartListID.string($0.id), name: $0.name) }
  }
}
