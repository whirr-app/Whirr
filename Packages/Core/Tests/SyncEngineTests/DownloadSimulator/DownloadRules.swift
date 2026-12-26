import Foundation
import GRDB
import Persistence

@testable import SyncEngine

enum DownloadRule: String, Sendable {
  case askedForStays = "DLS-R1"
  case keptStays = "DLS-R2"
  case downloadedPlaysOffline = "DLS-R3"
  case nothingSticks = "DLS-R4"
  case nothingIsLeftOver = "DLS-R5"
  case removedStaysRemoved = "DLS-R6"
  case settlingIsFinal = "DLS-R7"
  case mobileDataOffMeansOff = "DLS-R8"
  case simulatorIsSound = "sound"
}

struct DownloadFailure: Error, Sendable, Equatable {
  let rule: DownloadRule
  let detail: String
}

/// What the app holds and shows at one moment.
struct DownloadSample: Sendable, Equatable {
  struct Row: Sendable, Equatable {
    let id: Int64
    let target: SimulatedDownload
    let ino: String
    let state: DownloadState
    let isAutomatic: Bool
    /// Which source first asked. Nil for the listener.
    let source: DownloadRequestSource?
    let willRetry: Bool
    let path: String

    var line: String { "\(target.rawValue)/\(ino) #\(id) \(state.rawValue)\(willRetry ? " (will retry)" : "")" }
  }

  var rows: [Row] = []
  /// Item detail's status for each book.
  var books: [SimulatedDownload: ItemDownloadStatus] = [:]
  /// Each file under the downloads folder, by relative path.
  var files: [String: Data] = [:]
  var transfers: [FakeTransferService.Transfer] = []
  /// What Up Next would download, given the chance: each entry, and whether a removal declined it.
  var queued: [SimulatedDownload: Bool] = [:]
  var upNextIsOn = false
  var deletesEverythingPlayed = false
  var isPinned = false

  func rows(of target: SimulatedDownload) -> [Row] { rows.filter { $0.target == target } }

  var lines: [String] {
    rows.map(\.line)
      + transfers.map { "transfer \($0.number) for \($0.identity) \($0.isRunning ? "running" : "suspended")" }
      + files.keys.sorted().map { "file \($0)" }
      + SimulatedDownload.allCases.compactMap { target in
        queued[target].map { "Up Next: \(target.rawValue)\($0 ? " (declined)" : "")" }
      }
  }
}

/// What the listener last did to each download, and so what must be true of it now.
struct DownloadLedger {
  enum Wish: Equatable {
    /// Never asked for, or removed.
    case absent
    case wanted
    /// The show's own automation fetched it, and may take it away again.
    case automatic
    /// The app died before it answered, so either outcome will do. The next look decides.
    case unknown
  }

  /// What a list that downloads its members makes of one the listener removed.
  private enum Stance {
    case eager
    case declined
    /// The app died part-way, so either will do.
    case vague
  }

  private struct Entry {
    var wish = Wish.absent
    /// A transfer really failed since the listener last asked.
    var hasFailed = false
    /// Paused, resumed or removed by hand during this step.
    var wasTouched = false
    var isPaused = false
    var isQueued = false
    /// Removed by hand while in Up Next, so Up Next leaves it alone.
    var isDeclined = false
    /// The app died part-way, so the next look decides what Up Next holds.
    var queueIsUnknown = false
    /// Up Next or Saved for Later could have asked for it since the last look.
    var mayArrive = false
    /// Nil until published. Later episodes have higher numbers.
    var published: Int?
    /// Published while automatic downloads were on, and they have stayed on.
    var isNew = false
    /// The show has fetched it, or the listener has downloaded or removed it. A list fetching it and
    /// letting it go is neither, so the show still should.
    var isDecided = false
    var isFinished = false
    var isSaved = false
    var isMember = false
    var pin = Stance.eager
    var smart = Stance.eager
    /// Next in Series fetches a book once, ever, and never one the listener removed.
    var hasFollowed = false
    /// Finished during this step.
    var wasPlayed = false
  }

  private var entries = Dictionary(uniqueKeysWithValues: SimulatedDownload.allCases.map { ($0, Entry()) })
  private var previous = DownloadSample()
  private(set) var exemptions: [String: Int] = [:]

  /// How many episodes the show keeps, or nil while its automatic downloads are off.
  private var keep: Int?
  private var deletesPlayedAutomatic = false
  private var isPinned = false
  private var hasSmartList = false

  var members: [SimulatedDownload] { SimulatedDownload.allCases.filter { entries[$0]?.isMember == true } }

  mutating func setMember(_ target: SimulatedDownload, _ isMember: Bool) { entries[target]?.isMember = isMember }

  /// Leaving a list ends its decline, once a pass has seen it leave.
  mutating func forgetDecline(_ target: SimulatedDownload) { entries[target]?.pin = .eager }

  mutating func smartList(_ isOn: Bool) { hasSmartList = isOn }

  /// Whether a list that downloads its members includes this one, and how it feels about it.
  private func listStances(_ target: SimulatedDownload) -> [Stance] {
    guard let entry = entries[target], entry.isFinished == false else { return [] }
    return (isPinned && entry.isMember ? [entry.pin] : [])
      + (hasSmartList && target.episodeID != nil ? [entry.smart] : [])
  }

  mutating func downloadNewEpisodes(keep: Int?) {
    self.keep = keep
    if keep == nil { for target in SimulatedDownload.episodes { entries[target]?.isNew = false } }
  }

  mutating func deletePlayedAutomatic(_ isOn: Bool) { deletesPlayedAutomatic = isOn }

  /// An episode is new once, before anyone has touched it.
  func canPublish(_ target: SimulatedDownload) -> Bool {
    entries[target].map { $0.published == nil && $0.isDecided == false && $0.isFinished == false } ?? false
  }

  mutating func publish(_ target: SimulatedDownload) {
    let earlier = entries.values.compactMap(\.published).count
    entries[target]?.published = earlier
    entries[target]?.isNew = keep != nil
  }

  /// Zero keeps every episode.
  private func isKept(_ target: SimulatedDownload) -> Bool {
    guard let keep, keep > 0 else { return true }
    guard let published = entries[target]?.published else {
      return entries.values.compactMap(\.published).count < keep
    }
    return entries.values.compactMap(\.published).filter { $0 > published }.count < keep
  }

  /// The show's automation should fetch it, if nothing holds it up.
  private func isDue(_ target: SimulatedDownload) -> Bool {
    entries[target].map { $0.isNew && $0.isDecided == false && $0.isFinished == false && isKept(target) } ?? false
  }

  /// Listening to something takes it out of Saved for Later.
  mutating func listen(to target: SimulatedDownload) { entries[target]?.isSaved = false }

  func isFinished(_ target: SimulatedDownload) -> Bool { entries[target]?.isFinished == true }

  mutating func excuse(_ reason: String) { exemptions[reason, default: 0] += 1 }

  mutating func noteFailure(of target: SimulatedDownload) { entries[target]?.hasFailed = true }

  mutating func note(_ deed: SimulatedDownloadApp.Deed) {
    switch deed.act {
    case .download(let target):
      switch deed.result {
      case .done:
        entries[target]?.wish = .wanted
        entries[target]?.isDeclined = false
        entries[target]?.pin = .eager
        entries[target]?.smart = .eager
      case .refused: break
      case .cutOff:
        entries[target]?.queueIsUnknown = true
        entries[target]?.pin = .vague
        entries[target]?.smart = .vague
        if entries[target]?.wish != .wanted { entries[target]?.wish = .unknown }
      }
      entries[target]?.isDecided = true
    case .remove(let target): noteRemoval(of: target, deed.result)
    case .removeAll: for target in SimulatedDownload.allCases { noteRemoval(of: target, deed.result) }
    case .pause(let target):
      entries[target]?.wasTouched = true
      entries[target]?.isPaused = true
    case .resume(let target):
      entries[target]?.wasTouched = true
      entries[target]?.isPaused = false
      entries[target]?.hasFailed = false
    case .queue(let target):
      if entries[target]?.isQueued == false { entries[target]?.isDeclined = false }
      entries[target]?.isQueued = true
      entries[target]?.queueIsUnknown = deed.result != .done
    case .unqueue(let target):
      let mayArrive = arrives(target)
      entries[target]?.mayArrive = mayArrive
      entries[target]?.isQueued = false
      entries[target]?.isDeclined = false
      entries[target]?.queueIsUnknown = deed.result != .done
    case .save(let target):
      entries[target]?.mayArrive = true
      entries[target]?.isSaved = true
    case .pin: break
    case .unpin: for target in SimulatedDownload.allCases { entries[target]?.pin = .eager }
    case .finish(let target):
      // Tapping can start the app, whose first pass still sees it in Up Next.
      let mayArrive = arrives(target)
      entries[target]?.mayArrive = mayArrive
      entries[target]?.isFinished = true
      entries[target]?.isSaved = false
      entries[target]?.isQueued = false
      entries[target]?.isDeclined = false
      entries[target]?.wasPlayed = true
      entries[target]?.queueIsUnknown = deed.result != .done
    }
  }

  private func arrives(_ target: SimulatedDownload) -> Bool {
    entries[target].map { $0.mayArrive || ($0.isQueued && $0.isDeclined == false) } ?? false
  }

  private mutating func noteRemoval(of target: SimulatedDownload, _ result: SimulatedDownloadApp.Deed.Result) {
    let wasWanted = entries[target]?.wish != .absent
    let isQueued = entries[target]?.isQueued == true
    let old = entries[target] ?? Entry()
    entries[target] = Entry(
      wasTouched: true, isQueued: isQueued, isDeclined: isQueued, published: old.published, isNew: old.isNew,
      isDecided: old.isDecided || wasWanted, isFinished: old.isFinished, isSaved: old.isSaved,
      isMember: old.isMember, pin: old.pin, smart: old.smart,
      hasFollowed: old.hasFollowed || (wasWanted && result == .done))
    let stance: Stance = result == .done ? .declined : .vague
    if isPinned, old.isMember { entries[target]?.pin = stance }
    if hasSmartList, target.episodeID != nil { entries[target]?.smart = stance }
    entries[target]?.queueIsUnknown = result != .done
    if result != .done, wasWanted { entries[target]?.wish = .unknown }
  }

  // MARK: - Every event

  mutating func check(_ sample: DownloadSample) throws {
    isPinned = sample.isPinned
    for target in SimulatedDownload.allCases {
      let rows = sample.rows(of: target)
      try checkQueue(target, sample)
      adopt(rows, for: target, sample)
      try checkPresence(of: target, rows)
      try checkKept(target, rows)
      try checkPlayable(target, sample)
      if rows.contains(where: { $0.state == .failed }), entries[target]?.hasFailed == false {
        throw DownloadFailure(rule: .nothingSticks, detail: "\(target) shows a failure, but nothing failed")
      }
      entries[target]?.wasTouched = false
      entries[target]?.mayArrive = false
      entries[target]?.wasPlayed = false
      if rows.contains(where: \.isAutomatic) { entries[target]?.isDecided = true }
    }
    previous = sample
  }

  private mutating func adopt(_ rows: [DownloadSample.Row], for target: SimulatedDownload, _ sample: DownloadSample) {
    let isAutomatic = rows.contains { $0.isAutomatic }
    if entries[target]?.wish == .unknown {
      entries[target]?.wish = rows.isEmpty ? .absent : isAutomatic ? .automatic : .wanted
    }
    guard rows.isEmpty == false else {
      if mayLeave(target, sample) { forget(target) }
      return
    }
    // Once Up Next or Saved for Later has asked for it, only finishing it takes it away.
    if isAutomatic == false, entries[target]?.wish != .wanted, arrives(target) { entries[target]?.wish = .wanted }
    if isAutomatic, entries[target]?.wish == .absent, isDue(target) { entries[target]?.wish = .automatic }
    if isAutomatic == false, entries[target]?.wish == .absent { adoptFromList(rows, for: target) }
  }

  private mutating func adoptFromList(_ rows: [DownloadSample.Row], for target: SimulatedDownload) {
    if listStances(target).contains(where: { $0 != .declined }) { entries[target]?.wish = .wanted }
    if rows.allSatisfy({ $0.source == .nextInSeries }), entries[target]?.hasFollowed == false {
      entries[target]?.wish = .wanted
      entries[target]?.hasFollowed = true
    }
  }

  /// Whether a setting the listener turned on accounts for the download having gone.
  private func mayLeave(_ target: SimulatedDownload, _ sample: DownloadSample) -> Bool {
    guard let entry = entries[target], entry.wish != .absent else { return false }
    if entry.wasPlayed, sample.deletesEverythingPlayed { return true }
    if entry.isQueued == false, entry.isSaved == false, isReleased(target) { return true }
    guard entry.wish == .automatic, entry.isQueued == false else { return false }
    return isKept(target) == false || (deletesPlayedAutomatic && entry.isFinished)
  }

  /// The list that fetched it no longer wants it.
  private func isReleased(_ target: SimulatedDownload) -> Bool {
    let rows = previous.rows(of: target)
    guard let entry = entries[target], rows.isEmpty == false else { return false }
    let isPinHeld = isPinned && entry.isMember
    let isSmartHeld = hasSmartList && entry.isFinished == false
    return rows.allSatisfy { row in
      switch row.source {
      case .pinnedList: isPinHeld == false
      case .smartList: isSmartHeld == false && isPinHeld == false
      default: false
      }
    }
  }

  private mutating func forget(_ target: SimulatedDownload) {
    entries[target]?.wish = .absent
    entries[target]?.hasFailed = false
    entries[target]?.isPaused = false
  }

  private mutating func checkQueue(_ target: SimulatedDownload, _ sample: DownloadSample) throws {
    if entries[target]?.queueIsUnknown == true {
      entries[target]?.isQueued = sample.queued[target] != nil
      entries[target]?.isDeclined = sample.queued[target] ?? false
      entries[target]?.queueIsUnknown = false
    }
    let expected = entries[target].flatMap { $0.isQueued ? $0.isDeclined : nil }
    guard sample.queued[target] == expected else {
      throw DownloadFailure(
        rule: .removedStaysRemoved,
        detail: "Up Next holds \(target) wrongly: \(sample.lines)")
    }
  }

  private func checkPresence(of target: SimulatedDownload, _ rows: [DownloadSample.Row]) throws {
    if let wish = entries[target]?.wish, wish != .absent {
      guard rows.count == target.files.count, rows.allSatisfy({ $0.state != .deleting }) else {
        throw DownloadFailure(rule: .askedForStays, detail: "\(target) was asked for and has \(rows.map(\.line))")
      }
    } else if rows.isEmpty == false {
      throw DownloadFailure(rule: .removedStaysRemoved, detail: "\(target) is not wanted and has \(rows.map(\.line))")
    }
  }

  private func checkKept(_ target: SimulatedDownload, _ rows: [DownloadSample.Row]) throws {
    guard entries[target]?.wasTouched == false else { return }
    for row in rows {
      guard let before = previous.rows.first(where: { $0.id == row.id }) else { continue }
      if before.state == .completed, row.state != .completed {
        throw DownloadFailure(rule: .keptStays, detail: "\(row.line) had finished downloading")
      }
      if before.state == .paused, row.state != .paused {
        throw DownloadFailure(rule: .nothingSticks, detail: "\(row.line) was paused by hand")
      }
    }
  }

  private func checkPlayable(_ target: SimulatedDownload, _ sample: DownloadSample) throws {
    let rows = sample.rows(of: target)
    let isShown =
      target.episodeID == nil
      ? sample.books[target] == .completed : rows.contains { $0.state == .completed }
    guard isShown else { return }
    for file in target.files {
      guard let row = rows.first(where: { $0.ino == file.ino }), sample.files[row.path] == file.contents else {
        throw DownloadFailure(
          rule: .downloadedPlaysOffline, detail: "\(target) shows as downloaded without a good \(file.ino)")
      }
    }
  }

  // MARK: - Settled

  /// Everything wanted has finished, but for what the listener paused or what really failed.
  mutating func checkSettled(_ sample: DownloadSample) throws {
    for target in SimulatedDownload.allCases
    where sample.upNextIsOn && sample.queued[target] == false && sample.rows(of: target).isEmpty {
      throw DownloadFailure(rule: .nothingSticks, detail: "\(target) is in Up Next and never downloaded")
    }
    for target in SimulatedDownload.allCases
    where sample.rows(of: target).isEmpty && listStances(target).contains(.eager) {
      throw DownloadFailure(rule: .nothingSticks, detail: "\(target) is on a list and never downloaded")
    }
    for target in SimulatedDownload.allCases where isDue(target) && sample.rows(of: target).isEmpty {
      throw DownloadFailure(rule: .nothingSticks, detail: "\(target) is new and never downloaded")
    }
    for target in SimulatedDownload.allCases where entries[target]?.wish != .absent {
      let unfinished = sample.rows(of: target).filter { $0.state != .completed }
      if unfinished.isEmpty { continue }
      if entries[target]?.isPaused == true, unfinished.allSatisfy({ $0.state == .paused || $0.state == .failed }) {
        excuse("paused by hand")
        continue
      }
      guard unfinished.allSatisfy({ $0.state == .failed && $0.willRetry == false }) else {
        throw DownloadFailure(rule: .nothingSticks, detail: "\(target) settled as \(unfinished.map(\.line))")
      }
      excuse("failed until Try Again")
    }
    guard sample.transfers.isEmpty || sample.transfers.allSatisfy({ $0.isRunning == false }) else {
      throw DownloadFailure(rule: .nothingIsLeftOver, detail: "settled with \(sample.lines)")
    }
  }

  static func checkNoLeftovers(_ sample: DownloadSample) throws {
    let owned = Set(sample.rows.map(\.path))
    let orphans = sample.files.keys.filter { owned.contains($0) == false }.sorted()
    guard orphans.isEmpty else {
      throw DownloadFailure(rule: .nothingIsLeftOver, detail: "files without a row: \(orphans)")
    }
  }

  func failedTargets(in sample: DownloadSample) -> [SimulatedDownload] {
    SimulatedDownload.allCases.filter { target in sample.rows(of: target).contains { $0.state == .failed } }
  }
}
