import AppModel
import Persistence

/// What the Up Next sheet adds while a smart list runs (ADR 0016): the run first, in every state,
/// and the queue below it headed as playing after the list. Pure: no view, no environment.
nonisolated extension ListeningQueueSheetPresentation {
  struct RunRow: Sendable, Equatable, Identifiable {
    let id: String
    /// The show, whose cover the row draws.
    let itemID: String
    let title: String
    let subtitle: String
  }

  struct RunSection: Sendable, Equatable {
    let header: String
    let rows: [RunRow]
    /// Shown when the list has nothing left to play after the current episode.
    let emptyMessage: String?
    let stopLabel: String
    let stopHint: String
  }

  static func runSection(for run: SmartListRunModel.ActiveRun) -> RunSection {
    RunSection(
      header: playingFromHeader(listName: run.listName),
      rows: run.upcoming.map(runRow),
      emptyMessage: run.upcoming.isEmpty ? runEmptyMessage : nil,
      stopLabel: stopLabel(listName: run.listName),
      stopHint: stopHint)
  }

  /// A run row is always an episode: its title without the leading number, which leads the show line.
  private static func runRow(_ upcoming: SmartListRunModel.Upcoming) -> RunRow {
    let numbered = NumberedEpisodeTitle(upcoming.title)
    return RunRow(
      id: upcoming.id, itemID: upcoming.itemID, title: numbered.title,
      subtitle: PodcastCopy.numbered(upcoming.showTitle, episodeNumber: numbered.number))
  }

  static func playingFromHeader(listName: String) -> String { "Playing from \(listName)" }
  static func queueHeader(listName: String) -> String { "Up Next after \(listName)" }
  static func stopLabel(listName: String) -> String { "Stop \(listName)" }

  /// Run covers sit back with their muted text: the run's order is not the listener's to change.
  static let runCoverOpacity = 0.6

  static let runEmptyMessage = "Nothing else to play from this list."
  static let stopHint = "Ends the list. Up Next plays when this episode finishes."
}
