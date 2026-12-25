import AppModel
import Foundation
import Persistence
import Testing

@testable import Whirr

/// The Up Next sheet with an active smart list run (ADR 0016): the run section comes first in
/// every state, only with a run, and the queue under it says when it plays.
@Suite("Up Next sheet smart list run section")
struct ListeningQueueSheetSmartListRunTests {
  private typealias Presentation = ListeningQueueSheetPresentation

  private static let states: [Presentation.Content] = [.loading, .empty, .cleared, .rows]

  private static func run(upcoming: Int = 3) -> SmartListRunModel.ActiveRun {
    SmartListRunModel.ActiveRun(
      listID: 1, listName: "Commute",
      upcoming: (0..<upcoming).map {
        SmartListRunModel.Upcoming(
          itemID: "rss:1", episodeID: "e\($0)", title: "Title \($0)", showTitle: "Show")
      })
  }

  @Test("with no run the sheet is exactly the queue, in every state")
  func noRunNoSection() {
    for state in Self.states {
      let layout = Presentation.layout(content: state, run: nil)
      #expect(layout.runSection == nil)
      #expect(layout.queueHeader == nil)
      #expect(layout.content == state)
    }
  }

  @Test("with a run the section and the queue header are present in every state")
  func runShowsInEveryState() throws {
    for state in Self.states {
      let layout = Presentation.layout(content: state, run: Self.run())
      let section = try #require(layout.runSection)
      #expect(section.header == "Playing from Commute")
      #expect(section.stopLabel == "Stop Commute")
      #expect(section.rows.map(\.title) == ["Title 0", "Title 1", "Title 2"])
      #expect(section.rows.map(\.subtitle) == ["Show", "Show", "Show"])
      #expect(section.rows.map(\.itemID) == ["rss:1", "rss:1", "rss:1"], "each row draws its show's cover")
      #expect(section.emptyMessage == nil)
      #expect(layout.queueHeader == "Up Next after Commute")
      #expect(layout.content == state)
    }
  }

  @Test("a run row drops the number from its title and leads the show line with it")
  func runRowMovesTheEpisodeNumber() throws {
    let run = SmartListRunModel.ActiveRun(
      listID: 1, listName: "Commute",
      upcoming: [
        SmartListRunModel.Upcoming(
          itemID: "rss:1", episodeID: "a", title: "247. Why It Will Backfire", showTitle: "Show"),
        SmartListRunModel.Upcoming(
          itemID: "rss:1", episodeID: "b", title: "10 Things", showTitle: "Show"),
      ])
    let section = try #require(Presentation.layout(content: .rows, run: run).runSection)
    #expect(section.rows.map(\.title) == ["Why It Will Backfire", "10 Things"])
    #expect(section.rows.map(\.subtitle) == ["Ep 247 · Show", "Show"])
  }

  @Test("a run with nothing left after the current episode says so")
  func drainedRun() throws {
    let section = try #require(Presentation.layout(content: .rows, run: Self.run(upcoming: 0)).runSection)
    #expect(section.rows.isEmpty)
    #expect(section.emptyMessage == Presentation.runEmptyMessage)
  }

  // MARK: - Next in Series

  private static let successor = SeriesSuccessor(
    serverItemId: "book-6", title: "Moving Pictures", seriesLabel: "Discworld #10",
    isAudioDownloaded: false)

  @Test("with no run and no suggestion the sheet is the bare queue")
  func bareQueueIsNotSectioned() {
    for state in Self.states {
      #expect(Presentation.layout(content: state, run: nil, series: nil).isSectioned == false)
    }
  }

  @Test("a suggestion alone sections the list without a queue header, in every state")
  func suggestionAloneSections() throws {
    for state in Self.states {
      let layout = Presentation.layout(content: state, run: nil, series: Self.successor)
      #expect(layout.isSectioned)
      #expect(layout.runSection == nil)
      #expect(layout.queueHeader == nil)
      #expect(layout.content == state)
      let series = try #require(layout.seriesSection)
      #expect(series.header == "Next in Series")
      #expect(series.title == "Moving Pictures")
      #expect(series.subtitle == "Discworld #10")
      #expect(series.addLabel == "Add Moving Pictures to Up Next")
      #expect(series.identity == ListeningIdentity.audiobook(itemID: "book-6"))
    }
  }

  @Test("a run and a suggestion keep the run's queue header and both sections")
  func runAndSuggestion() {
    let layout = Presentation.layout(content: .rows, run: Self.run(), series: Self.successor)
    #expect(layout.runSection != nil)
    #expect(layout.queueHeader == "Up Next after Commute")
    #expect(layout.seriesSection != nil)
  }

  @Test("a successor whose id is not an audiobook identity offers nothing")
  func reservedIdentityOffersNothing() {
    let reserved = SeriesSuccessor(
      serverItemId: "rss:1", title: "Feed", seriesLabel: "S #2", isAudioDownloaded: false)
    #expect(Presentation.layout(content: .rows, run: nil, series: reserved).seriesSection == nil)
  }

  @Test("Stop clears the model's run")
  @MainActor
  func stopClearsTheRun() async {
    let model = SmartListRunModel()
    await model.stop()
    #expect(model.run == nil)
  }
}
