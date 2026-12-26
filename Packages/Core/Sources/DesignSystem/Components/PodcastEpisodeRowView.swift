import SwiftUI

/// One podcast episode row: an eyebrow, the title and synopsis at full width, then an action line
/// of play pill, download and actions. Playback and device transfer are separate textual+symbolic
/// values, so none of the states relies on color alone. Server availability is spoken but never
/// printed.
public struct PodcastEpisodeRowView: View {
  public let title: String
  /// One line of prose under the title: the server's episode subtitle, or the feed description
  /// reduced to plain text. Truncated rather than wrapped: the full text lives in the episode.
  public let synopsis: String?
  public let dateText: String
  /// Spoken in the row's value; the pill prints the visible length.
  public let durationText: String
  /// Spoken in the row's value; the pill draws how far through the episode is.
  public let progressText: String?
  public let playbackStatus: PodcastEpisodePlaybackStatus
  public let playbackStatusText: String
  public let serverAvailability: PodcastServerAudioAvailability
  public let serverAvailabilityText: String
  public let deviceStatus: PodcastEpisodeDeviceDownloadStatus
  /// What a tap on the trailing download control does, or `nil` for the states that answer no tap.
  public let downloadAction: MediaContextAction?
  /// The Apple Watch copy, in its own slot before the download control. `nil` for an episode with
  /// no Watch copy and no Watch app.
  public let watchMark: PodcastEpisodeWatchMark?
  /// The play control, or `nil` for a row with none.
  public let playPill: PodcastEpisodePlayPillState?
  /// False for a pill whose tap cannot work now, such as starting an episode that is unplayable
  /// offline.
  public let isPlayPillEnabled: Bool
  /// The screen's cover accent, spent on the play pill's ink and nowhere else (no fill). Nil
  /// leaves it on its default ink.
  public let accent: Color?
  /// The episode is being checked for ads now; drawn only while it is downloaded.
  public let isCheckingForAds: Bool
  /// Archived and shown anyway: the row keeps its place and its controls, in secondary ink, with
  /// the state leading its eyebrow rather than folded into the title.
  public let isArchived: Bool
  /// What tapping the row itself does. The caller names it, so the row can say "Opens the
  /// episode." on the show screen and something else elsewhere.
  public let selectionAccessibilityHint: String
  public let contextMenuAccessibilityLabel: String
  public let contextMenuAccessibilityHint: String
  /// Actions grouped exactly as they should appear in the native menu. Both the long-press menu
  /// and the visible ellipsis consume these sections, so their separators cannot drift apart.
  public let contextActionSections: [[MediaContextAction]]
  public var contextActions: [MediaContextAction] { contextActionSections.flatMap { $0 } }
  public let onSelect: () -> Void
  public let onSelectAction: (MediaContextAction) -> Void
  public let onPlayPill: () -> Void

  private static let ringDiameter: CGFloat = 20

  #if os(iOS)
    @Environment(\.editMode) private var editMode
  #endif

  private var isSelecting: Bool {
    #if os(iOS)
      editMode?.wrappedValue.isEditing == true
    #else
      false
    #endif
  }
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  public init(
    title: String,
    synopsis: String?,
    dateText: String,
    durationText: String,
    progressText: String?,
    playbackStatus: PodcastEpisodePlaybackStatus,
    playbackStatusText: String,
    serverAvailability: PodcastServerAudioAvailability,
    serverAvailabilityText: String,
    deviceStatus: PodcastEpisodeDeviceDownloadStatus,
    downloadAction: MediaContextAction?,
    watchMark: PodcastEpisodeWatchMark? = nil,
    playPill: PodcastEpisodePlayPillState? = nil,
    isPlayPillEnabled: Bool = true,
    accent: Color? = nil,
    isCheckingForAds: Bool = false,
    isArchived: Bool = false,
    selectionAccessibilityHint: String,
    contextMenuAccessibilityLabel: String,
    contextMenuAccessibilityHint: String,
    contextActionSections: [[MediaContextAction]],
    onSelect: @escaping () -> Void,
    onSelectAction: @escaping (MediaContextAction) -> Void,
    onPlayPill: @escaping () -> Void = {}
  ) {
    self.title = title
    self.synopsis = synopsis
    self.dateText = dateText
    self.durationText = durationText
    self.progressText = progressText
    self.playbackStatus = playbackStatus
    self.playbackStatusText = playbackStatusText
    self.serverAvailability = serverAvailability
    self.serverAvailabilityText = serverAvailabilityText
    self.deviceStatus = deviceStatus
    self.downloadAction = downloadAction
    self.watchMark = watchMark
    self.playPill = playPill
    self.isPlayPillEnabled = isPlayPillEnabled
    self.accent = accent
    self.isCheckingForAds = isCheckingForAds
    self.isArchived = isArchived
    self.selectionAccessibilityHint = selectionAccessibilityHint
    self.contextMenuAccessibilityLabel = contextMenuAccessibilityLabel
    self.contextMenuAccessibilityHint = contextMenuAccessibilityHint
    self.contextActionSections = contextActionSections
    self.onSelect = onSelect
    self.onSelectAction = onSelectAction
    self.onPlayPill = onPlayPill
  }

  /// Whether this row was handed a cover accent to spend.
  public var usesAccentMarks: Bool { accent != nil }

  public static let surface: MediaContentSurface = .ordinaryContent
  public let isButton = true
  /// The row answers a long press with the same actions its ellipsis button lists. The explicit
  /// button stays: it is the only discoverable and VoiceOver-reachable affordance, and a
  /// `.contextMenu` alone is neither.
  public let presentsActionsOnLongPress = true
  public let selectionMinimumHeight: CGFloat = WhirrMetric.minimumTouchTarget
  public let contextActionMinimumWidth: CGFloat = WhirrMetric.minimumTouchTarget
  public let contextActionMinimumHeight: CGFloat = WhirrMetric.minimumTouchTarget
  public static let topPadding: CGFloat = WhirrSpacing.xSmall
  /// None: the pill is shorter than the 44pt line it is centred in, so the line already leaves
  /// slack under the pill. Padding on top of that sat the controls visibly high in the row.
  public static let actionLineBottomPadding: CGFloat = 0
  /// The eyebrow: the date, number and type, led by Archived for an archived row. The length is
  /// the pill's to print.
  public var metadataTexts: [String] { isArchived ? [Self.archivedText, dateText] : [dateText] }
  public static let archivedText = "Archived"
  public static let archivedSystemImage = "archivebox"
  /// Two lines in every playback state. The show's `List` snaps a row that changes height in
  /// place, so a played row keeps its height and marking it finished is left to the pill's morph.
  public let synopsisLineLimit = 2
  /// What the open-card button draws, in order. The row iterates this, so the order asserted in
  /// tests is the order on screen.
  public var contentLines: [PodcastEpisodeRowLine] {
    var lines: [PodcastEpisodeRowLine] = [.metadata, .title]
    if let synopsis, synopsis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
      lines.append(.synopsis)
    }
    return lines
  }
  public var updatesFrequently: Bool { deviceStatus.updatesFrequently }
  /// The status strings the row prints as prose: none. Server availability says nothing an
  /// Audiobookshelf client can contradict, and playback and device state are each one glyph.
  /// All of it still reaches VoiceOver; see `accessibilityValue`.
  public var visibleStatusTexts: [String] { [] }
  /// Progress belongs to a thing in motion. `.completed` carries a fraction of `1`, which would
  /// pin a full-width bar under every downloaded episode.
  public var downloadProgressFraction: Double? {
    guard deviceStatus.kind == .downloading else { return nil }
    return deviceStatus.clampedProgressFraction
  }
  /// The download control is a button when the caller named an action for this state, and an inert
  /// glyph when it did not.
  public var isDownloadControlInteractive: Bool { downloadAction != nil }
  public var essentialTextLineLimit: Int? { layoutValues.essentialTextLineLimit }
  private var layoutValues: MediaRowLayoutValues {
    MediaRowLayoutValues.resolve(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
  }
  public var accessibilityLabel: String {
    if let synopsis, synopsis == title || synopsis.hasPrefix(title + ". ") {
      return synopsis
    }
    return [title, synopsis]
      .compactMap { value in
        guard let value, value.isEmpty == false else { return nil }
        return value
      }
      .joined(separator: ". ")
  }
  /// The downloaded glyph gives way to the ad check's only while the file is here.
  public var showsCheckingForAds: Bool { isCheckingForAds && deviceStatus.kind == .completed }

  /// The device state as VoiceOver hears it, with the ad check after it.
  public var deviceStatusText: String {
    showsCheckingForAds
      ? "\(deviceStatus.text), \(CheckingForAdsGlyph.accessibilityText)" : deviceStatus.text
  }

  public var accessibilityValue: String {
    // At either end the progress line already is the status ("Not played", "Played").
    let status = playbackStatusText == progressText ? nil : playbackStatusText
    let spoken: [String?] =
      (metadataTexts as [String?]) + [
        durationText, progressText, status, serverAvailabilityText,
        deviceStatusText, watchMark?.accessibilityText,
      ]
    return spoken.compactMap { value in
      guard let value, value.isEmpty == false else { return nil }
      return value
    }
    .joined(separator: ". ")
  }

  public var body: some View {
    Group {
      if isSelecting {
        // The enclosing List owns selection, hit testing, and accessibility selection traits.
        // No nested buttons or playback-state circles compete with its native edit controls.
        rowText
          .frame(maxWidth: .infinity, minHeight: selectionMinimumHeight, alignment: .leading)
          .contentShape(Rectangle())
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(accessibilityLabel)
          .accessibilityValue(accessibilityValue)
          .padding(.vertical, Self.topPadding)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          selectionButton
          actionLine
        }
        .padding(.top, Self.topPadding)
        .padding(.bottom, Self.actionLineBottomPadding)
      }
    }
  }

  /// The pill leads and download and the actions trail. At accessibility sizes the line wraps:
  /// the pill on its own line, the two controls below it.
  @ViewBuilder private var actionLine: some View {
    if layoutValues.axis == .vertical {
      VStack(alignment: .leading, spacing: 0) {
        playPillControl
        HStack(spacing: WhirrSpacing.small) {
          downloadControl.layoutPriority(1)
          contextMenu.layoutPriority(1)
        }
      }
    } else {
      HStack(spacing: WhirrSpacing.xSmall) {
        playPillControl
        Spacer(minLength: 0)
        downloadControl.layoutPriority(1)
        contextMenu.layoutPriority(1)
      }
    }
  }

  @ViewBuilder private var playPillControl: some View {
    if let playPill {
      PodcastEpisodePlayPill(state: playPill, accent: accent, action: onPlayPill)
        .accessibilityLabel("\(playPill.accessibilityLabel), \(title)")
        .disabled(isPlayPillEnabled == false)
    }
  }

  private var selectionButton: some View {
    Button(action: onSelect) {
      rowText
        .frame(maxWidth: .infinity, minHeight: selectionMinimumHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityValue(accessibilityValue)
    .accessibilityHint(selectionAccessibilityHint)
    .accessibilityAddTraits(
      updatesFrequently
        ? (isButton ? .isButton.union(.updatesFrequently) : .updatesFrequently)
        : (isButton ? .isButton : [])
    )
    // Long press raises the same sectioned list the ellipsis lists, so neither its entries nor its
    // separators can drift apart. Equatable so a caller re-rendering the row on a playhead tick
    // does not rebuild the menu under the listener; see `PodcastEpisodeRowActionMenu`.
    .contextMenu {
      MediaActionMenuItems(
        sections: contextActionSections, onSelectAction: onSelectAction
      )
      .equatable()
    }
  }

  private var rowText: some View {
    VStack(alignment: .leading, spacing: WhirrSpacing.xSmall) {
      ForEach(contentLines, id: \.self) { line in
        contentLine(line)
      }
    }
  }

  @ViewBuilder private func contentLine(_ line: PodcastEpisodeRowLine) -> some View {
    switch line {
    case .title:
      Text(title)
        .font(WhirrTypeToken.headline.font)
        .foregroundStyle(isArchived ? AnyShapeStyle(WashInk.secondary) : AnyShapeStyle(.primary))
        .fixedSize(horizontal: false, vertical: true)
    case .metadata:
      metadataText
        .font(WhirrTypeToken.caption.font)
        .foregroundStyle(WashInk.secondary)
        .fixedSize(horizontal: false, vertical: true)
    case .synopsis:
      // The one place truncation is right: the full text belongs to the episode, not the row.
      Text(synopsis ?? "")
        .font(WhirrTypeToken.body.font)
        .foregroundStyle(WashInk.secondary)
        .lineLimit(synopsisLineLimit)
    }
  }

  /// The eyebrow, led by the Apple Watch mark when the episode has a Watch copy. Inline
  /// rather than a trailing slot, so the mark appearing never narrows the title. Delivered is
  /// primary ink and pending secondary; VoiceOver reads it as its own phrase in the row's value.
  private var metadataText: Text {
    let metadata = metadataTexts.joined(separator: " · ")
    let text = watchMark?.leading(metadata) ?? Text(metadata)
    guard isArchived else { return text }
    return Text("\(Image(systemName: Self.archivedSystemImage)) \(text)")
  }

  /// The device-transfer state, as one trailing control. A tap performs the state's single primary
  /// action; the destructive and secondary ones stay behind the ellipsis, where they need a
  /// deliberate second gesture.
  @ViewBuilder private var downloadControl: some View {
    if let downloadAction {
      Button {
        onSelectAction(downloadAction)
      } label: {
        downloadControlGlyph
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        showsCheckingForAds
          ? "\(downloadAction.label), \(CheckingForAdsGlyph.accessibilityText)" : downloadAction.label
      )
      .accessibilityHint(downloadAction.hint)
    } else {
      downloadControlGlyph
        .accessibilityLabel(deviceStatusText)
    }
  }

  /// An indeterminate spinner is used until an RSS transfer has a declared total. A determinate
  /// ring is used once bytes can be measured; iOS has no determinate circular `ProgressView`, so
  /// that ring is drawn rather than styled.
  @ViewBuilder private var downloadControlGlyph: some View {
    Group {
      if deviceStatus.isIndeterminate {
        ProgressView()
          .progressViewStyle(.circular)
          .frame(width: Self.ringDiameter, height: Self.ringDiameter)
      } else if let downloadProgressFraction {
        DownloadProgressRing(
          progressFraction: downloadProgressFraction,
          systemImage: nil
        )
        .frame(width: Self.ringDiameter, height: Self.ringDiameter)
      } else if showsCheckingForAds {
        CheckingForAdsGlyph()
          .font(WhirrTypeToken.headline.font)
      } else {
        Image(systemName: deviceStatus.systemImage)
          .font(WhirrTypeToken.headline.font)
          .foregroundStyle(downloadGlyphStyle)
      }
    }
    .frame(
      minWidth: contextActionMinimumWidth,
      minHeight: contextActionMinimumHeight
    )
    .contentShape(Rectangle())
  }

  /// The row's trailing glyphs sit back in secondary ink, so they never outweigh the text. A
  /// downloaded episode's glyph is the one that takes the cover's colour: it reports a state worth
  /// seeing down the list, where the others only offer an action.
  private var downloadGlyphStyle: AnyShapeStyle {
    guard deviceStatus.kind == .completed else { return AnyShapeStyle(WashInk.secondary) }
    return accent.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary)
  }

  @ViewBuilder private var contextMenu: some View {
    if contextActions.isEmpty == false {
      PodcastEpisodeRowActionMenu(
        sections: contextActionSections,
        accessibilityLabel: contextMenuAccessibilityLabel,
        accessibilityHint: contextMenuAccessibilityHint,
        minimumWidth: contextActionMinimumWidth,
        minimumHeight: contextActionMinimumHeight,
        onSelectAction: onSelectAction
      )
      .equatable()
    }
  }
}
