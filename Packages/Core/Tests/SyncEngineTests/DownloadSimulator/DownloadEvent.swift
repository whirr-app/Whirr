import Foundation
import SyncEngine

/// Something the listener does. Safe in any state.
enum DownloadAct: Sendable, Equatable {
  case download(SimulatedDownload)
  case remove(SimulatedDownload)
  case pause(SimulatedDownload)
  /// Resume and Try Again are one call.
  case resume(SimulatedDownload)
  case removeAll
  /// Adds it to the end of Up Next.
  case queue(SimulatedDownload)
  case unqueue(SimulatedDownload)
  /// Adds it to Saved for Later afresh.
  case save(SimulatedDownload)
  /// Plays it to the end, which takes it out of Up Next.
  case finish(SimulatedDownload)
  /// Keeps the playlist downloaded.
  case pin
  case unpin

  var isResume: Bool {
    if case .resume = self { return true }
    return false
  }

  /// Asking the server about a book needs a token.
  var mayAskForABook: Bool {
    switch self {
    case .download(let target), .queue(let target), .save(let target): target.episodeID == nil
    case .pin: true
    case .remove, .pause, .resume, .removeAll, .unqueue, .finish, .unpin: false
    }
  }
}

/// One step of a history. Every step is safe in any state, so any subset of a history is a history.
enum DownloadEvent: Sendable, Equatable {
  enum Outcome: Sendable, Equatable {
    case finishes
    case failsWith(code: Int)
    case answers(status: Int)
    /// The connection closed early and the service took what it had for the whole file.
    case isCutShort
  }

  enum Network: Sendable, Equatable { case offline, mobile, wifi }

  case act(DownloadAct)
  /// The listener does something while the next such request is on its way.
  case during(SimulatedDownloadServer.Route, DownloadAct)
  /// The nth transfer that can move does. The app hears unless it is dead or callbacks are held.
  case transfer(Int, Outcome)
  case holdCallbacks
  case deliver
  case dieAt(crossing: Int, after: Bool)
  /// The system ends the app. Its transfers go on.
  case quit
  /// The listener swipes the app away, which cancels its transfers.
  case forceQuit
  /// Starts the app if it is not running. `handled` buffered events reach the coordinator before it
  /// reconciles, and then the listener does `first`.
  case launch(handled: Int, first: DownloadAct?)
  /// The app comes to the front.
  case foreground
  case network(Network)
  case downloadUpNext(QueueAutoDownloadPolicy)
  case downloadSaved(SavedShelfAutoDownloadPolicy)
  /// Automatic downloads for the show, keeping the latest `keep`. Nil turns them off.
  case downloadNewEpisodes(keep: Int?)
  /// `everything` is Delete When Finished; `automatic` is the show's own setting, for what it downloaded.
  case deletePlayed(everything: Bool, automatic: Bool)
  /// The show publishes this episode, and the app refreshes the show.
  case publish(SimulatedDownload)
  /// The playlist changes on the server, and the app refreshes the library.
  case join(SimulatedDownload)
  case leave(SimulatedDownload)
  /// A smart list that downloads the show's unplayed episodes is made, or deleted.
  case smartList(Bool)
  /// Plays a third of the book, so the next in its series is wanted.
  case listen(SimulatedDownload)
  case allowMobileData(Bool)
  case lowPower(Bool)
  case lowSpace(Bool)
  case serverIsUp(Bool)
  case expireToken
  case endSession
  case signIn
  case wait(minutes: Int)
  case settle
}

struct DownloadScenario: Sendable, Equatable {
  var events: [DownloadEvent]

  /// As Swift source, to paste into a regression test.
  var source: String {
    let prefix = "DownloadEvent."
    return "DownloadScenario(events: [\n"
      + events.map { event in
        "  ."
          + "\(event)".replacingOccurrences(of: "SyncEngineTests.", with: "")
          .replacingOccurrences(of: prefix, with: "")
          .replacingOccurrences(of: "DownloadAct.", with: ".")
          .replacingOccurrences(of: "SimulatedDownloadServer.Route.", with: ".")
          .replacingOccurrences(of: "SimulatedDownload.", with: ".")
          .replacingOccurrences(of: "Network.", with: ".")
          .replacingOccurrences(of: "Outcome.", with: ".")
          .replacingOccurrences(of: "Optional(", with: "(") + ",\n"
      }.joined() + "])"
  }
}
