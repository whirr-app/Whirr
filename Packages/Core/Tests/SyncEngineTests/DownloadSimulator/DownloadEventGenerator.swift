import Foundation

extension DownloadScenario {
  /// The whole history, chosen before the run starts. Nothing is random while it runs.
  init(seed: UInt64) {
    var random = SeededGenerator(seed: seed)
    // A few targets at a time, so what happens to one is searched deeply.
    let targets = Array(
      SimulatedDownload.allCases.shuffled(using: &random).prefix(Int.random(in: 1...4, using: &random)))
    let count = Int.random(in: 6...28, using: &random)
    events = Self.settings(&random)
    while events.count < count { events += Self.steps(on: targets, &random) }
    events.append(.settle)
  }

  /// Which automatic sources are on. Each history has a few, so each is also seen by itself.
  private static func settings(_ random: inout SeededGenerator) -> [DownloadEvent] {
    var events: [DownloadEvent] = []
    if Bool.random(using: &random) { events.append(.downloadUpNext(Bool.random(using: &random) ? .always : .wifiOnly)) }
    if Int.random(in: 0..<3, using: &random) == 0 {
      events.append(.downloadSaved(Bool.random(using: &random) ? .always : .wifiOnly))
    }
    if Bool.random(using: &random) { events.append(.downloadNewEpisodes(keep: Int.random(in: 0...2, using: &random))) }
    if Int.random(in: 0..<3, using: &random) == 0 {
      events.append(.deletePlayed(everything: Bool.random(using: &random), automatic: Bool.random(using: &random)))
    }
    if Int.random(in: 0..<3, using: &random) == 0 { events.append(.act(.pin)) }
    if Int.random(in: 0..<4, using: &random) == 0 { events.append(.smartList(true)) }
    return events
  }

  /// One step, or a few that belong together.
  private static func steps(on targets: [SimulatedDownload], _ random: inout SeededGenerator) -> [DownloadEvent] {
    let index = Int.random(in: 0..<4, using: &random)
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<24: return [.act(act(on: targets, &random))]
    case 24..<28:
      let target = targets.randomElement(using: &random)!
      let events: [DownloadEvent] = [.publish(target), .publish(target), .join(target), .join(target), .leave(target)]
      return [(events + [.listen(target)]).randomElement(using: &random)!]
    case 28..<48: return [.transfer(index, .finishes)]
    case 48..<56: return [.transfer(index, failure(&random))]
    case 56..<64: return outage(on: targets, &random)
    case 64..<69: return [.dieAt(crossing: Int.random(in: 1...6, using: &random), after: Bool.random(using: &random))]
    case 69..<72:
      let route = SimulatedDownloadServer.Route.allCases.randomElement(using: &random)!
      return route == .refresh
        ? [.during(route, act(on: targets, &random)), .expireToken, .transfer(index, .finishes)]
        : [.during(route, act(on: targets, &random)), .act(.download(targets.randomElement(using: &random)!))]
    case 72..<75: return [.holdCallbacks]
    case 75..<77: return [.deliver]
    case 77..<82: return [.network([.offline, .mobile, .wifi].randomElement(using: &random)!)]
    case 82..<84: return [.network(.wifi)]
    case 84..<87: return [.allowMobileData(Bool.random(using: &random))]
    case 87..<88: return [.lowPower(Bool.random(using: &random))]
    case 88..<91: return [.lowSpace(Bool.random(using: &random))]
    case 91..<92:
      let target = targets.randomElement(using: &random)!
      return Bool.random(using: &random)
        ? [
          .downloadNewEpisodes(keep: 0), .network(.mobile), .publish(target), .act(.download(target)),
          .act(.remove(target)),
        ]
        : [.act(.download(.book2)), .listen(.book1), .act(.remove(.book2))]
    case 92..<93: return [.serverIsUp(Bool.random(using: &random))]
    case 93..<94: return [.expireToken]
    case 94..<95: return Self.settings(&random)
    case 95..<96: return [.endSession]
    case 96..<97: return [.signIn]
    case 97..<99: return [.wait(minutes: [2, 15, 45, 180].randomElement(using: &random)!)]
    default:
      return [
        [.settle, .foreground, .downloadNewEpisodes(keep: nil), .smartList(false), .act(.unpin)].randomElement(
          using: &random)!
      ]
    }
  }

  /// The app ends, transfers may go on without it, and it starts again.
  private static func outage(
    on targets: [SimulatedDownload], _ random: inout SeededGenerator
  ) -> [DownloadEvent] {
    var steps: [DownloadEvent] = [Int.random(in: 0..<3, using: &random) == 0 ? .forceQuit : .quit]
    for _ in 0..<Int.random(in: 0...2, using: &random) {
      steps.append(
        .transfer(
          Int.random(in: 0..<4, using: &random),
          Int.random(in: 0..<4, using: &random) == 0 ? failure(&random) : .finishes))
    }
    let first = Int.random(in: 0..<3, using: &random) == 0 ? act(on: targets, &random) : nil
    steps.append(.launch(handled: Int.random(in: 0...2, using: &random), first: first))
    return steps
  }

  private static func act(on targets: [SimulatedDownload], _ random: inout SeededGenerator) -> DownloadAct {
    let target = targets.randomElement(using: &random)!
    switch Int.random(in: 0..<100, using: &random) {
    case 0..<24: return .download(target)
    case 24..<28: return .save(target)
    case 28..<34: return .finish(target)
    case 34..<44: return .queue(target)
    case 44..<48: return .unqueue(target)
    case 48..<66: return .remove(target)
    case 66..<80: return .pause(target)
    case 80..<98: return .resume(target)
    case 98: return [.pin, .unpin].randomElement(using: &random)!
    default: return .removeAll
    }
  }

  private static func failure(_ random: inout SeededGenerator) -> DownloadEvent.Outcome {
    switch Int.random(in: 0..<8, using: &random) {
    case 0..<3: .failsWith(code: NSURLErrorTimedOut)
    case 3: .failsWith(code: NSURLErrorCancelled)
    case 4: .failsWith(code: NSURLErrorCannotWriteToFile)
    case 5: .answers(status: 503)
    case 6: .answers(status: 404)
    default: .isCutShort
    }
  }
}
