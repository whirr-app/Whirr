import Foundation
import ReaderCore
import ReadiumNavigator
import ReadiumShared

extension ReadiumEPUBRenderer {
  /// The open's server-location locator, when the initial location is one and it resolves fresh.
  static func serverLocator(
    for location: EPUBInitialLocation?, in publication: Publication
  ) async -> Locator? {
    guard case .serverLocation(let cfi, let fraction) = location else { return nil }
    return await serverLocator(cfi, in: publication, fraction: fraction)
  }

  /// Resolves a server CFI, tracing only a fixed outcome word: never the CFI or a book number.
  static func serverLocator(
    _ cfi: String, in publication: Publication, fraction: Double?
  ) async -> Locator? {
    let outcome = await ReadiumServerLocationResolver.resolve(
      cfi, in: publication, fraction: fraction)
    switch outcome {
    case .resolved(let locator):
      ReaderTrace.emit("readium", ["stage": "server-location", "outcome": "resolved"])
      return locator
    case .unresolved:
      ReaderTrace.emit("readium", ["stage": "server-location", "outcome": "unresolved"])
    case .stale:
      ReaderTrace.emit("readium", ["stage": "server-location", "outcome": "stale"])
    }
    return nil
  }

  /// The fraction to fall back to: a progression open's own, or a server location's row fraction.
  static func progressionLocator(
    for location: EPUBInitialLocation?, in publication: Publication
  ) async -> Locator? {
    switch location {
    case .totalProgression(let progression), .serverLocation(_, let progression?):
      await publication.locate(progression: progression)
    case .serverLocation(_, nil), .position, nil:
      nil
    }
  }

  func go(toServerLocation cfi: String, totalProgression: Double?) async throws {
    guard lifecycle.state == .publicationOpen, let publication, let navigator else {
      throw ReadiumEPUBRendererError.noPublication
    }
    openMoveBracket()
    defer { closeMoveBracket() }
    // With text set, the navigator places the element by quote, as `go(toTextElement:)` does.
    if let locator = await Self.serverLocator(cfi, in: publication, fraction: totalProgression),
      await navigator.go(to: locator, options: .none)
    {
      return
    }
    guard let totalProgression else { throw ReadiumEPUBRendererError.navigationFailed }
    try await go(toTotalProgression: totalProgression)
  }
}
