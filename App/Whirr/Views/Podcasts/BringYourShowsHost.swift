import AppModel
import SwiftUI
import SyncEngine

/// What the Bring Your Shows sheet draws its rows from. Built by the podcasts-only Home, never by
/// the connected Podcasts tab: the shell's content value is the mode input, so onboarding cannot
/// appear by reading a preference.
struct BringYourShowsContent {
  let subscriptionOPMLModel: PodcastSubscriptionOPMLModel
  let podcastRefreshing: any PodcastRefreshing
  let listeningStatsModel: ListeningStatsModel?
  /// The shell's Add Podcast presentation, run once the sheet has gone.
  let onAddPodcast: @MainActor @Sendable () -> Void
}

/// Drives the Bring Your Shows sheet: decides once on appearance, marks the sheet seen on every
/// dismissal path, and lets Home's empty state reopen it.
@MainActor
@Observable
final class BringYourShowsHostModel {
  /// Whether the shell is the podcasts-only mode. Connected shells pass false and never present.
  private let isPodcastsOnly: Bool
  private let marker: any BringYourShowsMarking
  private let introduction: any PodcastIntroductionMarking
  private var hasDecided = false
  /// A row that opens another sheet waits for this sheet's dismissal before running.
  private var pendingDismissal: (@MainActor () -> Void)?

  var isPresented = false

  init(
    isPodcastsOnly: Bool,
    marker: any BringYourShowsMarking,
    introduction: any PodcastIntroductionMarking
  ) {
    self.isPodcastsOnly = isPodcastsOnly
    self.marker = marker
    self.introduction = introduction
  }

  /// The first appearance decides; switching tabs and back on the same shell does not re-decide.
  /// A nil count means the followed-shows projection has not loaded, so the sheet waits for the
  /// loaded count rather than mistaking an unread collection for an empty one.
  func onAppear(followedShowCount: Int?) {
    guard hasDecided == false, let followedShowCount else { return }
    hasDecided = true
    guard
      BringYourShowsPresentation.shouldPresent(
        isPodcastsOnly: isPodcastsOnly, followedShowCount: followedShowCount,
        seenVersion: marker.seenVersion())
    else { return }
    present()
  }

  /// Home's empty state. It reopens the sheet even after the first entry was dismissed.
  func openFromHome() {
    guard isPodcastsOnly else { return }
    present()
  }

  func dismiss() {
    dismiss(then: nil)
  }

  /// The Add Podcast row: this sheet must go before the shell raises the Add Podcast sheet.
  func dismiss(then action: (@MainActor () -> Void)?) {
    guard isPresented else {
      action?()
      return
    }
    pendingDismissal = action
    isPresented = false
    markSeen()
  }

  /// SwiftUI runs this for the skip button and for an interactive swipe alike.
  func sheetDismissed() {
    isPresented = false
    markSeen()
    let action = pendingDismissal
    pendingDismissal = nil
    action?()
  }

  private func present() {
    isPresented = true
    // Bring Your Shows replaces the introduction in the mode, so showing it is that sheet's sight.
    introduction.markSeen()
  }

  private func markSeen() {
    marker.markSeen()
    introduction.markSeen()
  }
}
