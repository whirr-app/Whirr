import AppModel
import DesignSystem
import SwiftUI

extension View {
  /// The sleep rewind sheet over the expanded player: Look Back's transcript of the minutes
  /// around the onset, opened from the banner's Look Back button. Kept out of `ExpandedPlayerView`,
  /// as Look Back's sheet is, because that file is at the size where a split is due.
  func sleptThroughSheet(
    _ controller: SleptThroughController, itemID: String, playback: PlaybackModel,
    accent: TranscriptAccent
  ) -> some View {
    modifier(
      SleptThroughSheetModifier(
        controller: controller, itemID: itemID, playback: playback, accent: accent))
  }
}

private struct SleptThroughSheetModifier: ViewModifier {
  @Bindable var controller: SleptThroughController
  let itemID: String
  let playback: PlaybackModel
  let accent: TranscriptAccent
  @Environment(SleepRewindOfferModel.self) private var offerModel: SleepRewindOfferModel?
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content
      .onChange(of: itemID) { _, _ in controller.discard() }
      .onChange(of: offerModel?.offer == nil) { _, _ in controller.offerEnded(offerModel: offerModel) }
      // A prefetch nobody saw stops with the player or the foreground; the tap resumes it.
      .onChange(of: scenePhase) { _, phase in
        if phase != .active { controller.cancelPrefetch() }
      }
      .onDisappear { controller.cancelPrefetch() }
      .sheet(
        isPresented: $controller.isPresented,
        onDismiss: { controller.sheetClosed(offerModel: offerModel) },
        content: {
          if let model = controller.model, let window = controller.window {
            // No bottom bar: tapping a sentence plays it and takes the offer, so the
            // way back to the suggested start floats over the text, labelled.
            LookBackSheet(
              model: model, playback: playback, accent: accent, style: Self.style(for: window)
            )
            .background { LookBackPlaybackFeed(model: model, playback: playback) }
            // Scroll-first, as Look Back: the text is read by scrolling.
            .themedSheet(
              accent: accent.fill, role: .form, detents: [.medium, .large],
              contentInteraction: .scrolls)
          }
        })
  }

  static func style(for window: SleptThroughWindow) -> LookBackSheetStyle {
    let landingTime = window.clockTime(at: window.landing)
    return LookBackSheetStyle(
      title: SleptThroughCopy.title,
      timestamps: .clock { window.clockTime(at: $0) },
      marker: .init(
        position: window.onsetPosition, text: SleptThroughCopy.fellAsleep(onset: window.onset),
        symbol: SleepRewindCopy.symbol),
      caption: .init(
        position: window.landing, time: landingTime.map { SleptThroughCopy.clock($0) },
        text: SleptThroughCopy.startHere(landing: landingTime, onset: window.onset),
        symbol: SleptThroughCopy.startSymbol),
      showsLater: true,
      openingScroll: .highlight,
      resumeTitle: SleptThroughCopy.backToStart,
      resumeSymbol: SleptThroughCopy.backToStartSymbol)
  }
}
