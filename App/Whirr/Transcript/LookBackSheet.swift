import AppModel
import DesignSystem
import SwiftUI

/// What differs between the sheets that show a `LookBackModel`: Look Back's, and sleep rewind's.
struct LookBackSheetStyle {
  enum Timestamps {
    /// "−12:30" back from the model's playhead.
    case countingBack
    /// The clock time a book position played at, from the listening trace; a position it does not
    /// place counts back instead.
    case clock((Double) -> Date?)
  }

  enum OpeningScroll {
    /// At the newest sentence, kept there as older text lands above.
    case bottom
    /// Centred on the highlighted sentence once it lands.
    case highlight
  }

  /// A divider drawn before the paragraph holding `position`, when the text holds it. It stands
  /// in for that paragraph's timestamp, which would name a time before the marker's.
  struct Marker {
    let position: Double
    let text: String
    var symbol: String? = nil

    /// The paragraph the divider goes before; nil when `position` is outside the text.
    func paragraphIndex(in paragraphs: TranscriptParagraphs) -> Int? {
      paragraphs.paragraphIndex(holding: position)
    }
  }

  /// A line naming the paragraph holding `position`, drawn in place of its timestamp: the time in
  /// bold, then what it is. Sleep rewind's suggested start, which sits before the marker's onset.
  struct Caption {
    let position: Double
    let time: String?
    let text: String
    var symbol: String? = nil
  }

  let title: String
  var timestamps: Timestamps = .countingBack
  var marker: Marker? = nil
  var caption: Caption? = nil
  var showsLater = false
  var openingScroll: OpeningScroll = .bottom
  /// The control back to the highlighted sentence, floating over the text once scrolled away.
  var resumeTitle = "Now"
  var resumeSymbol = "arrow.down.to.line"

  /// Look Back: the minutes before the playhead, counted back from it.
  static let lookBack = LookBackSheetStyle(title: LookBackCopy.title)

  /// When `position` played, for the clock style; nil counts back.
  func clockTime(at position: Double) -> Date? {
    guard case .clock(let clockTime) = timestamps else { return nil }
    return clockTime(position)
  }
}

/// The podcast transcript's reader, running backwards: it
/// opens at the newest sentence with the last few minutes transcribing above it, and Show Earlier
/// at the top transcribes further back. Rows are keyed by start time, not position, so they keep
/// their identity as older chunks arrive above them.
struct LookBackSheet: View {
  let model: LookBackModel
  let playback: PlaybackModel
  let accent: TranscriptAccent
  let style: LookBackSheetStyle

  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @State private var isConfirmingDownload = false
  @State private var wasBackgrounded = false

  var body: some View {
    NavigationStack {
      content
        .navigationTitle(style.title)
        .navigationSubtitle(
          model.playingFrom.map {
            LookBackCopy.playingFrom(
              TranscriptTimestampButton.text(
                start: $0, countingBackFrom: model.playhead, clockTime: style.clockTime(at: $0)))
          } ?? ""
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button(role: .close) { dismiss() }
              .tint(.primary)
          }
          if let itemID = model.source?.itemID {
            ToolbarItem(placement: .topBarTrailing) {
              TranscriptPlayPauseButton(
                playback: playback, itemID: itemID, episodeID: nil, isOffered: model.playingFrom != nil)
            }
          }
        }
    }
    .task { await model.appear() }
    .onDisappear { model.disappear() }
    // Foreground only: leaving cancels the chunk in flight, and coming back runs the rest.
    .onChange(of: scenePhase) { _, phase in
      switch phase {
      case .background:
        wasBackgrounded = true
        model.disappear()
      case .active where wasBackgrounded:
        wasBackgrounded = false
        Task { await model.appear() }
      default:
        break
      }
    }
    .sensoryFeedback(.selection, trigger: model.playingFrom)
    .adSkipDownloadConfirmation(
      isPresented: $isConfirmingDownload, message: LookBackCopy.downloadMessage,
      offersWiFiWait: false
    ) { _ in
      Task { await model.installAsset() }
    }
  }

  /// Scrolled away from the highlighted sentence.
  private var showsResume: Bool {
    model.isFollowing == false && model.highlightedSentenceIndex != nil
  }

  @ViewBuilder private var content: some View {
    if model.paragraphs.paragraphs.isEmpty {
      placeholder
    } else {
      reader
    }
  }

  /// The whole sheet while there is no text, in the transcript sheet's empty-state layout.
  @ViewBuilder private var placeholder: some View {
    switch model.state {
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .unavailable(.notDownloaded):
      ContentUnavailableView(
        LookBackCopy.notDownloadedTitle, systemImage: "arrow.down.circle",
        description: Text(LookBackCopy.notDownloadedMessage))
    case .unavailable(.noRecogniser):
      ContentUnavailableView(
        LookBackCopy.noRecogniserTitle, systemImage: "waveform.slash",
        description: Text(LookBackCopy.noRecogniserMessage))
    case .needsAsset:
      ContentUnavailableView {
        Label(LookBackCopy.needsAssetTitle, systemImage: "arrow.down.circle")
      } description: {
        Text(LookBackCopy.needsAssetMessage)
      } actions: {
        Button(LookBackCopy.download) { isConfirmingDownload = true }
          .transcriptPrimaryAction(accent)
      }
    case .installingAsset:
      working(LookBackCopy.needsAssetTitle, symbol: "arrow.down.circle", detail: LookBackCopy.downloading)
    case .waiting:
      working(LookBackCopy.waitingTitle, symbol: "hourglass", detail: LookBackCopy.waiting)
    case .transcribing:
      working(LookBackCopy.transcribing, symbol: "waveform", detail: LookBackCopy.transcribingDetail)
    case .ready:
      ContentUnavailableView {
        Label(LookBackCopy.noSpeech, systemImage: "waveform.slash")
      } description: {
        Text(LookBackCopy.noSpeechDetail)
      } actions: {
        if model.canLoadEarlier {
          Button(LookBackCopy.goFurtherBack) { model.loadEarlier() }
            .transcriptPrimaryAction(accent)
        }
      }
    case .failed(let failure):
      ContentUnavailableView {
        Label(LookBackCopy.failureTitle(failure), systemImage: "exclamationmark.bubble")
      } description: {
        Text(LookBackCopy.failureMessage(failure))
      } actions: {
        if failure.isRetryable {
          Button(LookBackCopy.tryAgain) { model.retry() }
            .transcriptPrimaryAction(accent)
        }
      }
    }
  }

  private func working(_ title: String, symbol: String, detail: String) -> some View {
    let indicator = LookBackWorkingIndicator(for: model.state)
    return ContentUnavailableView {
      Label {
        Text(title)
      } icon: {
        Image(systemName: symbol)
          .foregroundStyle(accent.fill)
          .symbolEffect(.variableColor.iterative, isActive: indicator == .animatedSymbol)
      }
    } description: {
      Text(detail)
    } actions: {
      if indicator == .spinner { ProgressView() }
    }
  }

  private var reader: some View {
    let markerIndex = style.marker?.paragraphIndex(in: model.paragraphs)
    let captionIndex = style.caption.flatMap { model.paragraphs.paragraphIndex(holding: $0.position) }
    let opensAtBottom = style.openingScroll == .bottom
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 22) {
          earlierRow
          ForEach(Array(model.paragraphs.paragraphs.enumerated()), id: \.element.start) { index, paragraph in
            row(
              paragraph, index: index, isMarked: index == markerIndex,
              isCaptioned: index == captionIndex)
          }
          if style.showsLater { laterRow }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
      }
      .defaultScrollAnchor(opensAtBottom ? .bottom : nil)
      .defaultScrollAnchor(opensAtBottom ? .bottom : nil, for: .sizeChanges)
      // Opening at the highlight: centred on it when the reader appears with it already there, and
      // kept there while the opening run lands older text above it. Text landing below moves
      // nothing.
      .onAppear {
        if opensAtBottom == false { scrollToHighlight(proxy, animated: false) }
      }
      .onChange(of: model.paragraphs.paragraphs.first?.start) { _, _ in
        guard opensAtBottom == false, model.isFollowing else { return }
        scrollToHighlight(proxy, animated: false)
      }
      .onScrollPhaseChange { _, phase in
        if phase == .interacting { model.stopFollowing() }
      }
      // On the sentence, not its index: an older chunk landing above moves the index alone, and
      // scrolling then sends the reader up into the new text and back down.
      .onChange(of: model.highlightedSentenceStart) { _, _ in
        guard model.isFollowing else { return }
        scrollToHighlight(proxy)
      }
      .onChange(of: model.isFollowing) { _, isFollowing in
        if isFollowing { scrollToHighlight(proxy) }
      }
      .overlay(alignment: .bottom) {
        if showsResume {
          TranscriptNowButton(title: style.resumeTitle, symbol: style.resumeSymbol) {
            model.resumeFollowing()
          }
        }
      }
    }
  }

  /// Above the oldest text: Show Earlier, what is happening further back, or why it goes no
  /// further. A button, not a load on reaching the top: the older text lands just below this row,
  /// so the row never leaves the screen and an automatic load would run on to the limit. Tapped,
  /// the earlier text appears right under it, to be read down into what was already there.
  private var earlierRow: some View {
    Group {
      // A later run in flight, or failed, reports in its own row below the text.
      if model.runDirection == .later {
        earlierIdle.disabled(true)
      } else {
        switch model.state {
        case .waiting:
          rowStatus(LookBackCopy.waiting, isWorking: true)
        case .failed(let failure):
          failureRow(failure)
        case .ready:
          earlierIdle
        case .loading, .unavailable, .needsAsset, .installingAsset, .transcribing:
          rowStatus(LookBackCopy.transcribingEarlier, isWorking: true)
        }
      }
    }
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder private var earlierIdle: some View {
    if model.reachesStartOfBook {
      rowStatus(LookBackCopy.reachesStart, isWorking: false)
    } else if model.reachesLimit {
      rowStatus(LookBackCopy.reachesLimit, isWorking: false)
    } else {
      Button(LookBackCopy.showEarlier, systemImage: "chevron.up") { model.loadEarlier() }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.primary)
        .accessibilityHint(LookBackCopy.showEarlierHint)
    }
  }

  /// After the newest text, mirroring Show Earlier: Show Later, its run, its failure, or where
  /// playback stopped.
  private var laterRow: some View {
    Group {
      if model.runDirection == .later {
        if case .failed(let failure) = model.state {
          failureRow(failure)
        } else {
          rowStatus(LookBackCopy.transcribingLater, isWorking: true)
        }
      } else if model.reachesLaterLimit {
        rowStatus(LookBackCopy.reachesLaterLimit, isWorking: false)
      } else if model.canLoadLater {
        Button(LookBackCopy.showLater, systemImage: "chevron.down") { model.loadLater() }
          .font(.footnote.weight(.semibold))
          .buttonStyle(.bordered)
          .buttonBorderShape(.capsule)
          .tint(.primary)
          .disabled(model.state != .ready)
          .accessibilityHint(LookBackCopy.showLaterHint)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private func failureRow(_ failure: LookBackModel.Failure) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Label(LookBackCopy.failureTitle(failure), systemImage: "exclamationmark.triangle")
        .font(.footnote)
        .foregroundStyle(.secondary)
      Spacer(minLength: WhirrSpacing.small)
      if failure.isRetryable {
        Button(LookBackCopy.tryAgain) { model.retry() }
          .font(.footnote.weight(.semibold))
          .tint(.primary)
      }
    }
  }

  private func rowStatus(_ text: String, isWorking: Bool) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      if isWorking { ProgressView() }
      Text(text)
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
    .multilineTextAlignment(.center)
    .accessibilityElement(children: .combine)
  }

  private func row(
    _ paragraph: TranscriptParagraphs.Paragraph, index: Int, isMarked: Bool, isCaptioned: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if isMarked, let marker = style.marker { markerDivider(marker) }
      if let heading = model.chapterHeadings[index] {
        Text(heading)
          .font(.title3.bold())
          .padding(.top, index == 0 ? 0 : 14)
          .accessibilityAddTraits(.isHeader)
      }
      if isCaptioned, let caption = style.caption {
        captionLine(caption)
      } else if isMarked == false || style.marker == nil {
        TranscriptTimestampButton(
          start: paragraph.start, countingBackFrom: model.playhead,
          clockTime: style.clockTime(at: paragraph.start)
        ) {
          model.playSentence(at: paragraph.firstSentenceIndex)
        }
      }
      TranscriptParagraphView(
        paragraph: paragraph, highlight: highlight(in: paragraph), accent: accent.fill,
        onTap: { model.playSentence(at: $0) }
      )
      .equatable()
    }
    .id(paragraph.start)
  }

  private func markerDivider(_ marker: LookBackSheetStyle.Marker) -> some View {
    HStack(spacing: WhirrSpacing.small) {
      Rectangle().fill(Color(uiColor: .separator)).frame(height: 1)
      HStack(spacing: 6) {
        if let symbol = marker.symbol { Image(systemName: symbol) }
        Text(marker.text)
      }
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(.primary)
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .background(.quaternary, in: Capsule())
      .fixedSize()
      Rectangle().fill(Color(uiColor: .separator)).frame(height: 1)
    }
    .padding(.vertical, 10)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(marker.text)
  }

  private func captionLine(_ caption: LookBackSheetStyle.Caption) -> some View {
    let symbol = caption.symbol.map { Text("\(Image(systemName: $0)) ") } ?? Text("")
    let time = caption.time.map { Text("\($0) · ").foregroundStyle(.primary) } ?? Text("")
    return Text("\(symbol)\(time)\(caption.text)")
      .font(.footnote.weight(.semibold))
      .foregroundStyle(.secondary)
      .accessibilityLabel([caption.time, caption.text].compactMap(\.self).joined(separator: ", "))
  }

  /// The opening sentence until one is tapped, then the one playing.
  private func highlight(in paragraph: TranscriptParagraphs.Paragraph) -> TranscriptParagraphView.Highlight {
    let range = paragraph.firstSentenceIndex..<(paragraph.firstSentenceIndex + paragraph.sentences.count)
    return TranscriptParagraphView.Highlight(
      current: model.highlightedSentenceIndex.flatMap { range.contains($0) ? $0 : nil },
      matches: [], selectedMatch: nil, selection: nil)
  }

  private func scrollToHighlight(_ proxy: ScrollViewProxy, animated: Bool = true) {
    guard let sentence = model.highlightedSentenceIndex,
      let index = model.paragraphs.paragraphIndex(containingSentence: sentence)
    else { return }
    let start = model.paragraphs.paragraphs[index].start
    if animated {
      withAnimation { proxy.scrollTo(start, anchor: .center) }
    } else {
      proxy.scrollTo(start, anchor: .center)
    }
  }
}

/// Feeds the player's position to the model, so the sentence playing after a tap is the one
/// highlighted. Its own view, so the position tick re-runs this body alone and not the sheet's.
struct LookBackPlaybackFeed: View {
  let model: LookBackModel
  let playback: PlaybackModel

  var body: some View {
    let time: Double? =
      playback.loadedItemID == model.source?.itemID && playback.loadedEpisodeID == nil
      ? playback.currentTime : nil
    Color.clear
      .onChange(of: time) { _, time in
        if let time { model.playbackMoved(to: time) }
      }
  }
}

extension TranscriptParagraphs {
  /// The paragraph holding `position`; nil when it is outside the text.
  func paragraphIndex(holding position: Double) -> Int? {
    guard let first = paragraphs.first, let last = sentences.last,
      position >= first.start, position <= last.end
    else { return nil }
    return paragraphs.lastIndex { $0.start <= position }
  }
}
