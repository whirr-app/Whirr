import AppModel
import DesignSystem
import SwiftUI

extension PodcastEpisodeCardView {
  func stacked(
    _ presentation: PodcastEpisodeCardPresentation,
    sections: [[PodcastEpisodeCardViewPresentation.ActionRow]]
  ) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
        header(presentation, split: false, sections: sections)
        playRow(presentation, split: false, sections: sections)
        UnavailableOfflineLine(title: OfflineTitle(itemID: itemID, episodeID: episodeID))
        notesSection(presentation, split: false)
        feedback
      }
      .padding(.top, Metric.topPadding)
      .padding(.horizontal, Metric.horizontalPadding)
      .padding(.bottom, Metric.bottomPadding)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height.rounded(.up)
      } action: { height in
        reportHeight?(height)
      }
    }
  }

  /// Keep Play next to a short title. When space runs out only the summary scrolls,
  /// so the whole control stays reachable without truncating either title.
  private func playbackPane(
    _ presentation: PodcastEpisodeCardPresentation,
    sections: [[PodcastEpisodeCardViewPresentation.ActionRow]]
  ) -> some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
      ScrollView {
        VStack(alignment: .leading, spacing: WhirrSpacing.medium) {
          header(presentation, split: true, sections: sections)
          UnavailableOfflineLine(title: OfflineTitle(itemID: itemID, episodeID: episodeID))
          feedback
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height.rounded(.up)
        } action: {
          headerHeight = $0
        }
      }
      .frame(maxHeight: headerHeight > 0 ? headerHeight : nil)

      playRow(presentation, split: true, sections: sections)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height.rounded(.up)
        } action: {
          playbackHeight = $0
        }
    }
    .padding(Metric.horizontalPadding)
    .frame(maxHeight: .infinity, alignment: .top)
  }

  func columns(
    _ presentation: PodcastEpisodeCardPresentation,
    sections: [[PodcastEpisodeCardViewPresentation.ActionRow]]
  ) -> some View {
    let summaryHeight = Metric.summaryContentHeight(header: headerHeight, playback: playbackHeight)
    return HStack(spacing: 0) {
      playbackPane(presentation, sections: sections)
        .frame(width: Metric.summaryWidth)
        .background((playAccent(presentation) ?? AppChrome.tint).opacity(0.14), ignoresSafeAreaEdges: .vertical)

      ScrollView {
        notesSection(presentation, split: true)
          .padding(Metric.horizontalPadding)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height.rounded(.up)
          } action: {
            notesHeight = $0
          }
      }
    }
    .onChange(of: max(summaryHeight, notesHeight), initial: true) { _, height in
      reportHeight?(height)
    }
  }

  @ViewBuilder
  private var feedback: some View {
    if let actionErrorMessage = model.actionErrorMessage {
      Text(actionErrorMessage)
        .font(WhirrTypeToken.caption.font)
        .foregroundStyle(.red)
    }

    if model.serverSaveStatus != .none,
      let serverSaveStatusText = model.serverSaveFeedbackMessage
    {
      Text(serverSaveStatusText)
        .font(WhirrTypeToken.caption.font)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(
          NativeEpisodeServerSaveCopy.accessibilityLabel(for: model.serverSaveStatus))
    }
  }
}
