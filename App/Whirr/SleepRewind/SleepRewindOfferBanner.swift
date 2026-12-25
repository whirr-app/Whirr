import AppModel
import DesignSystem
import PlayerCore
import SwiftUI

/// The morning-after offer over the top of a book's expanded player, just under the dismiss
/// handle, styled as the sleep-timer restart note. At the top it covers the cover, never the
/// transport, so the listener can ignore it and press play. The two never show together anyway:
/// that note follows a resume within the timer's grace, and no offer is checked until half an hour
/// after the stop.
struct SleepRewindOfferBanner: View {
  let model: SleepRewindOfferModel
  let offer: SleepRewindTarget
  let chapters: [PlaybackChapter]
  /// Opens the sleep rewind sheet; nil for a streamed book, which has no Look Back.
  let lookBack: (() -> Void)?

  var body: some View {
    let title = SleepRewindCopy.title
    let detail = SleepRewindCopy.detail(target: offer, chapters: chapters)
    let rewind = SleepRewindCopy.rewind(seconds: offer.skippedBack)
    VStack(alignment: .leading, spacing: WhirrSpacing.small) {
      HStack(alignment: .top, spacing: WhirrSpacing.small) {
        Image(systemName: SleepRewindCopy.symbol)
          .font(WhirrTypeToken.headline.font)
          .frame(width: 28, height: 28)
          .background(.primary.opacity(0.08), in: Circle())
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(WhirrTypeToken.body.font.weight(.semibold))
          Text(detail)
            .font(WhirrTypeToken.subheadline.font)
            .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        // Not Now as the banner's close: it frees the row for Look Back.
        Button(SleepRewindCopy.notNow, systemImage: "xmark", action: model.dismiss)
          .labelStyle(.iconOnly)
          .font(WhirrTypeToken.caption.font.weight(.bold))
          .foregroundStyle(.secondary)
          .frame(width: 28, height: 28)
          .background(.primary.opacity(0.08), in: Circle())
          .buttonStyle(.plain)
          .contentShape(Circle())
      }
      HStack(spacing: WhirrSpacing.small) {
        if let lookBack {
          Button(SleptThroughCopy.lookBack, systemImage: SleptThroughCopy.lookBackSymbol, action: lookBack)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(.primary)
        }
        // The long amount where the row has room beside Look Back, else the abbreviated one.
        Button(action: accept) {
          ViewThatFits(in: .horizontal) {
            Text(rewind)
            Text(SleepRewindCopy.rewind(seconds: offer.skippedBack, abbreviated: true))
          }
        }
        .accessibilityLabel(rewind)
        .appPrimaryCapsule()
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
      .controlSize(.regular)
    }
    .padding(WhirrSpacing.medium)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.primary.opacity(0.1), lineWidth: 0.5)
    }
    .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
    .padding(.horizontal, WhirrSpacing.medium)
    .padding(.top, PlayerMetric.dismissHandleHeight + WhirrSpacing.xSmall)
    // One element with two actions, so VoiceOver reads the offer once.
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(title). \(detail)")
    .accessibilityAction(named: rewind, accept)
    .accessibilityAction(named: SleepRewindCopy.notNow, model.dismiss)
    .accessibilityActions {
      if let lookBack {
        Button(SleptThroughCopy.lookBack, action: lookBack)
      }
    }
  }

  private func accept() {
    Task { await model.accept() }
  }
}

extension View {
  /// On a book's expanded player: the offer banner over the top edge, and the Set Up tip's
  /// action. Kept out of `ExpandedPlayerView`, which is due a split, as the Look Back tip
  /// trigger is.
  func sleepRewindOffer(
    itemID: String, isBook: Bool, navigation: NavigationModel,
    chapters: @escaping () -> [PlaybackChapter],
    sleptThrough: SleptThroughController, playback: PlaybackModel,
    isDownloaded: @escaping (String) -> Bool, isMetered: @escaping () -> Bool
  ) -> some View {
    modifier(
      SleepRewindOfferModifier(
        itemID: itemID, isBook: isBook, navigation: navigation, chapters: chapters,
        sleptThrough: sleptThrough, playback: playback, isDownloaded: isDownloaded,
        isMetered: isMetered))
  }
}

private struct SleepRewindOfferModifier: ViewModifier {
  let itemID: String
  let isBook: Bool
  let navigation: NavigationModel
  let chapters: () -> [PlaybackChapter]
  let sleptThrough: SleptThroughController
  let playback: PlaybackModel
  let isDownloaded: (String) -> Bool
  /// Cellular or Low Data Mode, read once as the banner's prefetch starts.
  let isMetered: () -> Bool
  @Environment(SleepRewindOfferModel.self) private var model: SleepRewindOfferModel?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    let offer = isBook ? model?.offer.flatMap { $0.itemID == itemID ? $0 : nil } : nil
    content
      .overlay(alignment: .top) {
        ZStack {
          if let model, let offer {
            SleepRewindOfferBanner(
              model: model, offer: offer, chapters: chapters(),
              lookBack: SleptThroughPresentation.offersLookBack()
                ? { Task { await sleptThrough.show(playback: playback, offerModel: model) } } : nil
            )
            .transition(
              reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
          }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.28, extraBounce: 0.08), value: offer?.onset)
      }
      .environment(\.sleepRewindSetUp, setUp)
      // Transcribe the window as the banner appears, for a loaded book that is local or on an
      // unmetered link.
      .task(id: offer?.onset) {
        guard let model, offer != nil, let window = model.sleptThroughWindow,
          SleptThroughPresentation.prefetches(
            isDownloaded: isDownloaded(itemID),
            isLoaded: playback.isLoaded(itemID: itemID, episodeID: nil), isMetered: isMetered())
        else { return }
        await sleptThrough.start(window: window, playback: playback, offerModel: model)
      }
  }

  private var setUp: SleepRewindSetUp? {
    guard isBook, let model,
      SleepRewindSettingsPresentation.offersSetUp(
        isHealthDataAvailable: model.isHealthDataAvailable, isEnabled: model.isEnabled)
    else { return nil }
    let navigation = navigation
    return SleepRewindSetUp {
      navigation.collapsePlayer()
      navigation.navigate(
        to: NavigationModel.Destination(section: .settings, path: [.playbackSettings]))
    }
  }
}
