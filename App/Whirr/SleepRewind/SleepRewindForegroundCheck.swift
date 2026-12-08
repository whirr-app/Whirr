import AppModel
import Persistence
import SwiftUI

extension View {
  /// On the library shell: checks the now-playing book for a due sleep rewind offer when it changes
  /// and whenever the app comes back, so the mini player can name the offer without the expanded
  /// player opening. Coming back also reopens Health's change
  /// observation if an error ended it. On the shell rather than the bar, because
  /// the bar's accessory does not inherit this environment.
  ///
  /// It never calls `playerOpened(itemID:)`: holding the Look Back tip is the expanded player's.
  func sleepRewindForegroundCheck(
    model: SleepRewindOfferModel?, nowPlaying: ListeningIdentity?
  ) -> some View {
    modifier(
      SleepRewindForegroundCheckModifier(
        model: model, bookID: SleepRewindForegroundCheckModifier.bookID(of: nowPlaying)))
  }
}

private struct SleepRewindForegroundCheckModifier: ViewModifier {
  let model: SleepRewindOfferModel?
  let bookID: String?
  @Environment(\.scenePhase) private var scenePhase

  /// Offers are books-only, so an episode checks nothing.
  static func bookID(of identity: ListeningIdentity?) -> String? {
    guard let identity, case .audiobook(let itemID) = identity.source else { return nil }
    return itemID
  }

  func body(content: Content) -> some View {
    content
      .task(id: bookID) { await check() }
      .onChange(of: scenePhase) { _, phase in
        guard phase == .active else { return }
        model?.resumeObservingSleepData()
        Task { await check() }
      }
  }

  private func check() async {
    guard let model, let bookID else { return }
    await model.check(itemID: bookID)
  }
}
