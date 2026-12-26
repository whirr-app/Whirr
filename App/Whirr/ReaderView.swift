import AppModel
import DesignSystem
import Persistence
import ReaderCore
import SwiftUI
import SyncEngine

/// Which sheet, if any, the reader opens with. Production always passes `nil`; the harness uses it
/// to land directly on a panel without simulating a tap.
enum ReaderPanel: Equatable {
  case appearance
  case toc
  case search
}

struct ReaderView: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @State var model: ReaderModel
  @State var brightnessController: ReaderBrightnessController?
  @State var brightnessLevel = 0.0
  @State var isShowingAppearance = false
  @State var appearanceDetent: PresentationDetent = .medium
  @State var appearancePath: [ReaderAppearanceLevel] = []
  /// Customise was tapped at half height and waits for the sheet to reach full height.
  @State var isCustomisePending = false
  /// The open book's passage for the appearance sample, read when Customise opens.
  @State var sampleText: String?
  /// The page a release would land on while a finger is on the rail. Held past the release until
  /// the seek reports its landing, so the readout never flicks back to the page being left.
  @State private var scrubPreview: ReaderProgressDisplay?
  @State private var isScrubSettling = false
  @State private var readAlongInteraction = 0
  @State var isShowingTOC = false
  @State var isShowingSearch = false
  @State var pendingSearchHitID: String?
  @State var draftTheme: DesignSystem.ReaderTheme = .light
  @State var draftAutoTheme = false
  @State var draftAutoDayTheme: DesignSystem.ReaderTheme = .light
  @State var draftFontFamily: DesignSystem.ReaderFontFamily = .publisher
  @State var draftAlignment: DesignSystem.ReaderTextAlignment = .publisherDefault
  @State var draftFontSize = 0.0
  @State var draftPublisherStyles = true
  @State var draftLineSpacing = 0.0
  @State var draftWordSpacing = 0.0
  @State var draftLetterSpacing = 0.0
  @State var draftParagraphSpacing = 0.0
  @State var draftHyphenation = false
  @State var draftMargins = 0.0
  @State var draftScrollMode = false

  let title: String
  @State var renderer: any EPUBRendering
  let onThemeChange: (DesignSystem.ReaderTheme?) -> Void
  /// The app's effective appearance, which Auto follows. Not the environment's scheme: the reader
  /// sets its own window's scheme from its theme, so that would read back the reader's choice.
  let appColorScheme: ColorScheme
  let injectedTOC: [TOCEntry]
  let initialPanel: ReaderPanel?
  /// Where the reader lands on this opening, when it was raised from a contents entry.
  let initialTarget: ReaderRestoreTarget?
  /// Read from here's request, when the player raised the reader to find the audio's place.
  let pickUpRequest: ReaderPickUpRequest?
  /// Whether this opening may offer to read on from the audio.
  let mayOfferPickUp: Bool
  /// Whether this opening runs Go There at once.
  let goesToAudio: Bool
  /// Whether this opening follows the audio at once: the player's Read Along raised it.
  let followsAudio: Bool
  /// Whether this opening runs Read from here once reading: the player had no request to hand
  /// over, as its audio was streamed or not on the phone.
  let readsFromAudio: Bool
  /// The player, for the read-along pill's transport.
  let playback: PlaybackModel?

  init(
    itemID: String,
    title: String,
    category: ItemMediaCategory,
    stateReading: any ReaderStateReading,
    progress: any ReaderProgressAccessing,
    extrasAccess: any ItemDetailExtrasAccess = NoOpItemDetailExtrasAccess(),
    preferencesStore: any ReaderPreferencesStoring,
    downloadIntents: any DownloadIntents,
    renderer: any EPUBRendering,
    appLifecycle: any AppLifecycle,
    playback: PlaybackModel? = nil,
    onThemeChange: @escaping (DesignSystem.ReaderTheme?) -> Void = { _ in },
    appColorScheme: ColorScheme = .light,
    injectedTOC: [TOCEntry] = [],
    initialPanel: ReaderPanel? = nil,
    initialTarget: ReaderRestoreTarget? = nil,
    pickUp: ReaderPickUpDependencies? = nil,
    pickUpRequest: ReaderPickUpRequest? = nil,
    mayOfferPickUp: Bool = false,
    goesToAudio: Bool = false,
    followsAudio: Bool = false,
    readsFromAudio: Bool = false
  ) {
    self.title = title
    self.followsAudio = followsAudio && pickUpRequest == nil
    self.readsFromAudio = readsFromAudio && pickUpRequest == nil
    self.playback = playback
    self.mayOfferPickUp = mayOfferPickUp && pickUpRequest == nil
    self.goesToAudio = goesToAudio && pickUpRequest == nil
    self.initialTarget = initialTarget
    self.pickUpRequest = pickUpRequest
    // A dismissed book can still be saving its last anchor. Keep its Readium
    // navigator and position stream separate from the next cover, even on reopen.
    let renderer: any EPUBRendering = renderer is ReadiumEPUBRenderer ? ReadiumEPUBRenderer() : renderer
    _renderer = State(initialValue: renderer)
    self.onThemeChange = onThemeChange
    self.appColorScheme = appColorScheme
    self.injectedTOC = injectedTOC
    self.initialPanel = initialPanel
    let playbackInterlock: any ReaderPlaybackInterlock
    if let playback {
      playbackInterlock = PlaybackReaderInterlock(playback: playback)
    } else {
      playbackInterlock = NoOpReaderPlaybackInterlock()
    }
    _model = State(
      initialValue: ReaderModel(
        itemID: itemID,
        category: category,
        stateReading: stateReading,
        progress: progress,
        extrasAccess: extrasAccess,
        preferencesStore: preferencesStore,
        downloadIntents: downloadIntents,
        renderer: renderer,
        appLifecycle: appLifecycle,
        playbackInterlock: playbackInterlock,
        pickUp: pickUp
      ))
  }

  var theme: DesignSystem.ReaderTheme {
    ReaderPresentation.designTheme(for: model.preferences, appScheme: appColorScheme)
  }

  var palette: ReaderThemePalette { theme.palette }

  var windowTheme: DesignSystem.ReaderTheme? {
    ReaderPresentation.windowTheme(for: model.preferences, appScheme: appColorScheme)
  }

  private var isReading: Bool {
    if case .reading = model.state { return true }
    return false
  }

  /// The renderer is not `@Observable`, so `isSearchable` alone is read once: a book that finishes
  /// opening after the chrome first draws would leave the action hidden until something unrelated
  /// invalidated the body. Pairing it with the model state that flips on open gives a dependency.
  private var isSearchable: Bool { isReading && renderer.isSearchable }

  var tocEntries: [TOCEntry] {
    (renderer as? ReadiumEPUBRenderer)?.openedPublication?.toc ?? injectedTOC
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ReaderView")
    #endif
    interactiveReader
      .onChange(of: scenePhase) { _, newPhase in
        guard let brightnessController else { return }
        switch newPhase {
        case .active:
          brightnessController.didBecomeActive()
        case .inactive, .background:
          brightnessController.willResignActive()
        @unknown default:
          break
        }
      }
      .onDisappear {
        onThemeChange(nil)
        // The back button restores through `ReaderPresentation.dismiss`, early enough that the
        // library is never revealed at the borrowed level. This is the backstop for every other way
        // the cover can go away: a logout or an environment rebuild tears the reader down without
        // ever calling `close()`, and launch recovery would not run again until the next launch.
        // `leaveReader()` is idempotent, so the ordinary path still restores once.
        brightnessController?.leaveReader()
        Task { await model.close() }
      }
      .alert(ReaderCopy.finishFailed, isPresented: $model.finishFailed) {
        Button("Try Again") { Task { await model.markFinished() } }
        Button("Cancel", role: .cancel) {}
      }
      .sheet(isPresented: $isShowingAppearance) {
        appearanceSheet
          .accessibilityIdentifier(ReaderAccessibilityID.appearanceSheet)
          // A half-height glass sheet leaves the page visible above it, so each change is seen as
          // it is made. Customise grows it to full height.
          .presentationDetents([.medium, .large], selection: $appearanceDetent)
          // Without this the system dims the page at every detent, hiding the change being made.
          .presentationBackgroundInteraction(.enabled(upThrough: .medium))
          .modifier(TrailingSheetPlacement())
      }
      .sheet(isPresented: $isShowingTOC) {
        tocSheet
          .accessibilityIdentifier(ReaderAccessibilityID.tocSheet)
          .presentationDetents([.large])
      }
      .sheet(isPresented: $isShowingSearch, onDismiss: navigateToPendingSearchHit) {
        searchSheet
          .accessibilityIdentifier(ReaderAccessibilityID.searchSheet)
          .presentationDetents([.large])
      }
  }

  private var interactiveReader: some View {
    readerSurface
      .task { await openReader() }
      .task(id: isReading) {
        guard isReading, let readium = renderer as? ReadiumEPUBRenderer else { return }
        readium.hostViewController.onPageSwipe = { [model] in model.pageSwiped() }
        defer { readium.hostViewController.onPageSwipe = nil }
        for await zone in readium.tapEvents {
          guard isReading else { return }
          handle(ReaderPresentation.intent(for: zone))
        }
      }
      .onChange(of: model.progressDisplay) {
        if isScrubSettling {
          isScrubSettling = false
          scrubPreview = nil
        }
      }
      // A seek that never reports back must not leave the readout on its preview.
      .task(id: isScrubSettling) {
        guard isScrubSettling else { return }
        try? await Task.sleep(for: .seconds(3))
        if Task.isCancelled == false {
          isScrubSettling = false
          scrubPreview = nil
        }
      }
      // Listen from here has started the audio: the listener is going back to it.
      .onChange(of: model.didStartListening) { _, started in
        if started { close() }
      }
      .onChange(of: model.preferences) { _, preferences in
        syncAppearanceDraft(with: preferences)
        onThemeChange(ReaderPresentation.windowTheme(for: preferences, appScheme: appColorScheme))
      }
      .onChange(of: appColorScheme) { _, scheme in appColorSchemeChanged(to: scheme) }
      .onChange(of: scenePhase, initial: true) { _, phase in
        (renderer as? ReadiumEPUBRenderer)?.setSceneActive(phase == .active)
      }
      .modifier(
        ReaderReadAlongChromeModifier(
          model: model, renderer: renderer, playback: playback,
          isPresentingSheet: isShowingAppearance || isShowingTOC || isShowingSearch,
          interaction: readAlongInteraction)
      )
  }

  private var readerSurface: some View {
    NavigationStack {
      readerPage
        .toolbar { readerToolbar }
        // The controls share an overlay with the offers so they never reflow the page.
        .overlay(alignment: .bottom) {
          VStack(spacing: 8) {
            returnOffer
            readAlongPill
            if model.isChromeVisible {
              readerControls
                .transition(.opacity)
            }
          }
        }
        .overlay(alignment: .top) { pickUpBanner }
    }
    .readerAudioDialog(model: model, isReading: isReading)
    .animation(ReaderChromeMotion.animation(reduceMotion: reduceMotion), value: model.returnPoint)
    .animation(ReaderChromeMotion.animation(reduceMotion: reduceMotion), value: model.pickUp)
    .animation(
      ReaderChromeMotion.animation(reduceMotion: reduceMotion), value: model.readAlong?.status
    )
    // Driven by the value rather than by `withAnimation` at the toggle sites:
    // `ReaderModel.turnPage(fromTap:)` hides the chrome from inside the model, where the view has
    // no call site to wrap.
    .animation(
      ReaderChromeMotion.animation(reduceMotion: reduceMotion),
      value: model.isChromeVisible
    )
    .environment(\.colorScheme, theme == .dark ? .dark : .light)
    .statusBarHidden(
      ReaderPresentation.isStatusBarHidden(chromeVisible: model.isChromeVisible)
    )
    // The cover's own window preference. `RootView` resolves the same value for the shell, but a
    // presenting view's preference does not reach a full-screen cover's status bar.
    .preferredColorScheme(ReaderPresentation.windowScheme(for: theme))
    // Give the screen its own container so its identifier cannot replace the page/control IDs.
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(ReaderAccessibilityID.screen)
  }

  private func openReader() async {
    if let screen = SystemScreenBrightness() {
      let controller = ReaderBrightnessController(
        screen: screen,
        store: DefaultsReaderBrightnessStore()
      )
      brightnessLevel = screen.brightness
      controller.enterReader()
      brightnessController = controller
    }
    // Before the open: the renderer resolves Auto when it builds the navigator.
    (renderer as? ReadiumEPUBRenderer)?.setAppIsDark(appColorScheme == .dark)
    onThemeChange(windowTheme)
    await model.open(
      initialTarget: initialTarget, mayOfferPickUp: mayOfferPickUp, goesToAudio: goesToAudio,
      followsAudio: followsAudio, readsFromAudio: readsFromAudio)
    if let pickUpRequest { model.readFromHere(pickUpRequest) }
    syncAppearanceDraft(with: model.preferences)
    onThemeChange(windowTheme)
    switch initialPanel {
    case .appearance: isShowingAppearance = true
    case .toc: isShowingTOC = true
    case .search:
      if isSearchable { isShowingSearch = true }
    case nil: break
    }
  }

  private var readerPage: some View {
    ZStack {
      palette.backgroundColor
        .ignoresSafeArea(edges: .all)

      // Mounted from `.opening`, not `.reading`: Readium finishes a navigation only once the
      // navigator's web view has laid out, which needs it in a window, and the restore that
      // gates `.reading` is itself a navigation. See `ReaderModel.isPageMounted`.
      if model.isPageMounted {
        ReadiumSurface(renderer: renderer)
          // Covered, never hidden: `.hidden()` or a zero opacity would stop the web view laying
          // out, which is the deadlock above. This only keeps the occluded page out of the
          // accessibility tree, where it would otherwise duplicate the state view's identifier.
          .accessibilityHidden(model.isPageObscured)
          .accessibilityIdentifier(ReaderAccessibilityID.page)
          .accessibilityLabel("Book page")
          .accessibilityAction(named: Text("Turn page left")) {
            turnPage(.left)
          }
          .accessibilityAction(named: Text("Turn page right")) {
            turnPage(.right)
          }
          .accessibilityAction(
            named: Text(ReaderCopy.readerControlsActionLabel(chromeVisible: model.isChromeVisible))
          ) {
            model.toggleChrome()
          }
      }

      if let furniture = ReaderPageFurniture.make(
        isReading: isReading,
        isReflowable: model.reflowControlsEnabled,
        isScrollMode: model.preferences.isScrollMode,
        bookTitle: title,
        footerReadout: model.preferences.footerReadout,
        progress: model.progressDisplay)
      {
        ReaderPageFurnitureView(
          furniture: furniture, chromeVisible: model.isChromeVisible, palette: palette,
          onSelectFooterReadout: { readout in Task { await model.selectFooterReadout(readout) } })
      }

      // The opaque cover, drawn over the mounted page rather than instead of it.
      if model.isPageObscured {
        palette.backgroundColor
          .ignoresSafeArea(edges: .all)
        ReaderStateView(model: model, theme: theme)
      }

    }
  }

  @ToolbarContentBuilder
  private var readerToolbar: some ToolbarContent {
    // Inserted and removed as a toolbar item rather than hiding the navigation bar, which the
    // system slides off the top instead of fading like the bottom bar.
    if model.isChromeVisible {
      ToolbarItem(placement: .topBarLeading) {
        Button(role: .close, action: close)
          .accessibilityLabel(ReaderCopy.closeReader)
          .accessibilityIdentifier(ReaderAccessibilityID.back)
      }
    }
  }

  private var readerControls: some View {
    HStack(spacing: 12) {
      progressRail
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)

      if model.isFinishOfferVisible {
        Button {
          Task { await model.markFinished() }
        } label: {
          readerActionLabel(ReaderCopy.markAsFinished, systemImage: "checkmark.circle")
        }
        .glassEffect(.regular, in: .circle)
        .accessibilityLabel(ReaderCopy.markBookAsFinished)
        .accessibilityHint(ReaderCopy.markAsFinishedHint)
        .accessibilityIdentifier(ReaderAccessibilityID.finishOffer)
      }

      HStack(spacing: 0) {
        Button(action: beginAppearanceEdit) {
          readerActionLabel(ReaderCopy.appearance, systemImage: "textformat.size")
        }
        .accessibilityIdentifier(ReaderAccessibilityID.appearance)

        readerMenu
      }
      .glassEffect(.regular, in: .capsule)
    }
    .buttonStyle(.plain)
    .font(.title3)
    .padding(.horizontal, 20)
    .padding(.bottom, 8)
  }

  private var progressRail: some View {
    ReaderProgressRail(
      progressFraction: model.progressDisplay.percentage,
      accessibilityLabel: ReaderCopy.readingProgress,
      accessibilityValue: ReaderCopy.progressAccessibilityValue(
        percentText: model.progressDisplay.percentText,
        pageText: model.progressDisplay.pageText),
      theme: theme,
      onAdjust: { direction in
        turnPage(direction == .increment ? .right : .left)
      },
      onSeek: { fraction in
        Task { await model.seek(toTotalProgression: fraction) }
      },
      onScrub: { preview in
        if let preview {
          isScrubSettling = false
          scrubPreview = model.scrubPreview(forTotalProgression: preview.fraction)
        } else {
          isScrubSettling = true
        }
      }
    )
    .modifier(
      ReaderRailReadoutPlacement(
        readout: scrubPreview.map { ReaderProgressReadout.make(scrubbing: $0) }
          ?? ReaderProgressReadout.make(progress: model.progressDisplay),
        palette: palette)
    )
    // Keeps the track's ends and the readout clear of the capsule's rounded ends.
    .padding(.horizontal, ReaderPresentation.railCapsuleInset)
    .frame(minWidth: 88, maxWidth: 560)
    .accessibilityIdentifier(ReaderAccessibilityID.progress)
  }

  private func readerActionLabel(_ title: String, systemImage: String) -> some View {
    Label(title, systemImage: systemImage)
      .labelStyle(.iconOnly)
      .frame(width: 48, height: 48)
      .contentShape(Rectangle())
  }

  private var readerMenu: some View {
    Menu {
      let actions = ReaderPresentation.menuActions(
        isSearchable: isSearchable,
        canListenFromHere: isReading && model.canListenFromHere,
        canReadAlong: isReading && model.canReadAlong)
      ForEach(actions, id: \.self) { action in
        Button {
          perform(action)
        } label: {
          Label(menuTitle(for: action), systemImage: action.systemImage)
        }
        .accessibilityIdentifier(action.accessibilityIdentifier)
      }
    } label: {
      readerActionLabel(ReaderCopy.readerMenu, systemImage: "ellipsis")
    }
    .accessibilityIdentifier(ReaderAccessibilityID.menu)
  }

  @ViewBuilder
  private var returnOffer: some View {
    if let returnPoint = model.returnPoint, isReading {
      ReaderReturnToast(
        returnPoint: returnPoint,
        onGoBack: { Task { await model.goBack() } },
        onDismiss: { model.dismissReturnPoint() }
      )
      .padding(.bottom, 12)
      .transition(
        reduceMotion
          ? .opacity : .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
    }
  }

  @ViewBuilder
  private var pickUpBanner: some View {
    // The audiobook's question is a dialog, not a banner.
    if let status = model.pickUp, status != .needsAudio, isReading {
      ReaderPickUpBanner(
        status: status,
        gap: model.pickUpOfferGap,
        onInstall: { model.installPickUpAsset() },
        onGoThere: { model.goThere() },
        onRetryAudio: { model.retryAudioDownload() },
        onDismiss: { model.dismissPickUp() }
      )
      .padding(.top, 8)
      .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }
  }

  @ViewBuilder
  private var readAlongPill: some View {
    if let readAlong = model.readAlong, let status = readAlong.status, isReading,
      ReaderReadAlongChrome.showsPill(status: status, chromeVisible: model.isChromeVisible)
    {
      ReaderReadAlongPill(
        status: status,
        transport: playback.map {
          PlayerTransportIntents(playback: $0, itemID: model.itemID, episodeID: nil)
        },
        onResume: { readAlong.resumeFollowing() },
        onFindAgain: { readAlong.follow() },
        onClose: { readAlong.stop() }
      )
      // Any touch on the pill restarts the chrome's fade.
      .simultaneousGesture(TapGesture().onEnded { readAlongInteraction &+= 1 })
      .padding(.bottom, 12)
      .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
  }

  private func menuTitle(for action: ReaderMenuAction) -> String {
    switch action {
    case .contents: ReaderCopy.contents
    case .search: ReaderCopy.search
    case .listenFromHere: ReaderCopy.listenFromHere
    case .readAlong: ReaderCopy.readAlong
    }
  }

  private func perform(_ action: ReaderMenuAction) {
    switch action {
    case .contents: isShowingTOC = true
    case .search: isShowingSearch = true
    case .listenFromHere: model.listenFromHere()
    case .readAlong: model.startReadAlong()
    }
  }

  private func handle(_ intent: ReaderTapIntent) {
    switch intent {
    case .toggleChrome: model.toggleChrome()
    case .turnPage(let direction): Task { await model.turnPage(fromTap: direction) }
    }
  }

  private func turnPage(_ direction: ReaderPageDirection) {
    Task { await model.turnPage(direction) }
  }

  private func close() {
    ReaderPresentation.dismiss(
      onThemeChange: onThemeChange,
      dismissCover: { dismiss() },
      leaveReader: { brightnessController?.leaveReader() })
    Task { await model.close() }
  }

  /// The sheet must finish dismissing before the navigator is asked to move. The renderer retains
  /// the hit's locator after the panel drops its stream, so this delayed handoff is still safe.
  private func navigateToPendingSearchHit() {
    guard let id = pendingSearchHitID else { return }
    pendingSearchHitID = nil
    // A dismissed panel has no place to show a navigation failure, so the model absorbs it.
    Task { await model.goToSearchHit(id: id) }
  }

  func isCurrent(_ entry: TOCEntry) -> Bool {
    guard let position = model.currentPosition else { return false }
    return entry.href == position.href || entry.position == position.position
  }
}
