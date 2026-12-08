import Foundation
import ReaderCore

extension FakeEPUBRendering: ReadAlongRendering {
  public func sentences(inTextElement id: String) async -> [BookTextSentence] {
    readAlongSentences[id] ?? []
  }

  public func highlightReadAlong(id: String?) async {
    readAlongHighlights.append(id)
  }

  public func readAlongTargetVisibility(id: String) async -> ReadAlongTargetVisibility {
    if let visibility = readAlongVisibility[id] { return visibility }
    return onScreenReadAlongTargets.contains(id) ? .onScreen : .offScreen
  }

  /// Brings whatever ran on past the page fully onto the new one.
  public func turnReadAlongPage() async -> Bool {
    readAlongPageTurns += 1
    for (id, visibility) in readAlongVisibility {
      if case .runsOn = visibility { readAlongVisibility[id] = .onScreen }
    }
    return true
  }

  public func go(toReadAlongTarget id: String) async -> Bool {
    goToReadAlongTargets.append(id)
    onScreenReadAlongTargets.insert(id)
    return true
  }

  public func readAlongUserMoves() -> AsyncStream<Void> {
    readAlongMoves?.finish()
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    readAlongMoves = continuation
    return stream
  }

  /// A page move the reader made that no model call saw, such as an in-text link.
  public func simulateReadAlongUserMove() {
    readAlongMoves?.yield()
  }

  /// The highlight now drawn: the last one applied, nil when cleared or never drawn.
  public var currentReadAlongHighlight: String? {
    readAlongHighlights.last ?? nil
  }
}
