import ABSApi
import AppModel
import DesignSystem
import Persistence
import SwiftUI

/// The shared host for an episode card. Both the library shell and expanded player supply their
/// own model and navigation closures, while this wrapper owns the sheet's size-class contract and
/// dismissal affordance.
struct PodcastEpisodeCardSheet: View {
  let itemID: String
  let episodeID: String
  let coverClient: any ArtworkServing
  let paletteService: CoverPaletteService
  let navigation: NavigationModel
  let playback: PlaybackModel
  let makeModel: () -> PodcastEpisodeCardModel
  let host: PodcastEpisodeCardHost
  var listContext: NavigationModel.SmartListContext?
  var transcriptCoordinator: EpisodeTranscriptCoordinator?

  @Environment(\.dismiss) private var dismiss
  /// The window's size class, not the sheet's. See `EnvironmentValues.windowHorizontalSizeClass`.
  @Environment(\.windowHorizontalSizeClass) private var windowHorizontalSizeClass

  @State private var notesHeight: CGFloat = 0
  @Environment(\.dynamicTypeSize) private var typeSize

  private typealias Metric = PodcastEpisodeCardViewPresentation.Metric

  private var mode: SheetViewPresentation.Mode {
    SheetViewPresentation.mode(for: windowHorizontalSizeClass, role: .episodeCard)
  }

  @ViewBuilder
  var body: some View {
    switch mode {
    case .compactDetents:
      // Detents and drag indicator, no navigation bar: it would cost the `.medium` detent vertical
      // space the notes are short of. Content interaction stays `.automatic`: the body is one
      // `ScrollView`, so `.scrolls` would take every vertical drag and leave the grabber as the
      // only way to `.large`. System Liquid Glass at `.medium` shows cover art under the notes; a
      // fixed grey fell below AA there (ADR 0012), so secondary copy uses hierarchical ink.
      card(onSystemGlass: true)
        .presentationDetents(PodcastEpisodeCardViewPresentation.detents)
        .presentationDragIndicator(.visible)
    case .regularPage:
      // Measure the loaded content inside the scroll view. The loading spinner must never
      // determine the sheet height, and long notes must remain scrollable in short windows.
      NavigationStack {
        GeometryReader { proxy in
          card(sheetWidth: proxy.size.width)
        }
        .frame(maxWidth: Metric.cardMaxWidth)
        .frame(maxWidth: .infinity)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
          }
        }
      }
      .presentationSizing(
        CardSize(
          width: typeSize > .xLarge ? 620 : Metric.cardMaxWidth,
          height: Metric.sheetHeight(content: notesHeight, accessible: typeSize.isAccessibilitySize))
      )
      .presentationDragIndicator(.hidden)
    case .compactLarge, .regularForm, .regularFitted, .regularFullPage, .exempt:
      card()
    }
  }

  /// A fitted navigation stack can keep the loading view's height after its ideal
  /// frame changes. Put the measurement in the proposal so the sheet resizes too.
  private nonisolated struct CardSize: PresentationSizing {
    let width: CGFloat
    let height: CGFloat

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
      ProposedViewSize(width: width, height: height)
    }
  }

  private func card(onSystemGlass: Bool = false, sheetWidth: CGFloat = 0) -> some View {
    PodcastEpisodeCardView(
      itemID: itemID,
      episodeID: episodeID,
      coverClient: coverClient,
      paletteService: paletteService,
      navigation: navigation,
      playback: playback,
      makeModel: makeModel,
      host: host,
      onSystemGlass: onSystemGlass,
      listContext: listContext,
      transcriptCoordinator: transcriptCoordinator,
      sheetWidth: sheetWidth,
      reportHeight: onSystemGlass ? nil : { notesHeight = $0 }
    )
    #if PERF_INVESTIGATION
      .modifier(MicrostutterSheetAblation())
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("podcast.episode.sheet")
    #endif
  }
}
