import DesignSystem
import Foundation
import ReaderCore
import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import UIKit

/// A dumb Readium 3.11 adapter for the frozen `EPUBRendering` boundary.
///
/// Readium 3.11's EPUB navigator owns its resource-serving surface; this adapter starts no
/// `GCDHTTPServer`/`ReadiumAdapterGCDWebServer`, so there is no server, URL, port or teardown to
/// manage, and scene background/return creates no external URL. A second successful open prepares
/// the replacement before closing the current publication; a failed open leaves the current
/// publication and position stream alone. Callers `stop()` at logout or environment rebuild, then
/// `start()` and `open()` after return. Every close, replacement, stop and failed-open path is
/// explicit; cleanup is not a `deinit` hook.
@MainActor
final class ReadiumEPUBRenderer: EPUBRendering, EPUBNavigatorDelegate {
  /// Readium takes the maximum of these values and the window safe-area insets, keyed by vertical
  /// size class. They are fixed so the page never repaginates as the chrome and status bar come
  /// and go, and deep enough that the running header and footer (`ReaderPageFurnitureView`) sit in
  /// blank margin. The chrome may overlay the text while it shows; hiding it reclaims the page.
  /// Starting values; tune on device.
  static let contentInsets: [UIUserInterfaceSizeClass: EPUBContentInsets] = [
    .compact: (top: 56, bottom: 68),
    .regular: (top: 112, bottom: 72),
  ]

  private lazy var httpClient = DefaultHTTPClient(ephemeral: true)
  private lazy var assetRetriever = AssetRetriever(httpClient: httpClient)
  private lazy var parser = DefaultPublicationParser(
    httpClient: httpClient,
    assetRetriever: assetRetriever,
    pdfFactory: DefaultPDFDocumentFactory()
  )
  private lazy var opener = PublicationOpener(parser: parser)

  private(set) var lifecycle = ReadiumEPUBRendererLifecycle()
  private(set) var publication: Publication?
  private(set) var navigator: EPUBNavigatorViewController?
  /// The metadata returned by the current publication for App-side reader chrome (TOC and the
  /// fixed-layout capability). ReaderModel remains the owner of open state and restore policy.
  private(set) var openedPublication: OpenedEPUBPublication?
  private var inputObserverTokens = Set<InputObservableToken>()
  let hostViewController = ReadiumEPUBRendererHostViewController()
  private(set) var currentPreferences = ReaderPreferences()
  /// The app's effective appearance, which Auto follows. `nil` until the reader supplies it; the
  /// host's trait is the fallback, but it reflects the reader window, which follows Auto itself.
  private var appIsDarkOverride: Bool?
  /// The app's appearance recorded while the scene was not active, applied once it is.
  private var heldAppIsDark: Bool?
  private var isSceneActive = true

  private var positionStream: AsyncStream<ReadingPosition>
  private var positionContinuation: AsyncStream<ReadingPosition>.Continuation?
  private var tapStream: AsyncStream<ReadiumEPUBTapZone>
  private var tapContinuation: AsyncStream<ReadiumEPUBTapZone>.Continuation?

  var searchGeneration = 0
  var searchLocators: [String: Locator] = [:]
  var searchTask: Task<Void, Never>?
  var searchIterator: (any SearchIterator)?
  var searchContinuation: AsyncThrowingStream<[ReaderSearchHit], any Error>.Continuation?
  /// Pick-up's element locators from the last `textElements()`, by element id. They locate book
  /// text, so they are dropped when the publication closes.
  var textElementLocators: [String: Locator] = [:]
  var textElementOrder: [String] = []
  /// The first block on screen for the last reported position.
  var latestReadingAnchor: ReadingAnchor?
  /// The position whose anchor is being taken, and the task taking it.
  var anchorRequestPosition: ReadingPosition?
  var pendingAnchorTask: Task<Void, Never>?
  /// The outbound CFI's spine and last walked resource. It holds book text, so it is dropped when
  /// the publication closes.
  var outboundCFICache: ReadiumOutboundCFI.Cache?
  /// Read-along's sentence locators by sentence id, and the sentences already tokenised by
  /// element id. Both hold book text, so they are dropped with `textElementLocators`.
  var sentenceLocators: [String: Locator] = [:]
  var sentencesByElement: [String: [BookTextSentence]] = [:]
  /// The target the `"readalong"` decoration is drawn on and its resource, and a counter that
  /// lets a superseded highlight call stop between its two applies.
  var readAlongHighlight: (id: String, href: String)?
  var readAlongHighlightGeneration = 0
  /// Whirr's own moves in flight; a location reported outside one is the reader's move.
  var moveBracket = ReadAlongMoveBracket()
  var isHoldingWhileInactive = false
  var userMoveContinuation: AsyncStream<Void>.Continuation?

  init() {
    let position = Self.makeStream(ReadingPosition.self)
    positionStream = position.stream
    position.continuation.finish()
    positionContinuation = nil

    let taps = Self.makeStream(ReadiumEPUBTapZone.self)
    tapStream = taps.stream
    taps.continuation.finish()
    tapContinuation = nil
    hostViewController.onLayoutTransition = { [weak self] finished in
      self?.layoutTransition(finished: finished)
    }
  }

  var lifecycleState: EPUBRenderingLifecycleState { lifecycle.state }

  var positionUpdates: AsyncStream<ReadingPosition> { positionStream }

  var isSearchable: Bool {
    guard lifecycle.state == .publicationOpen, let publication else { return false }
    return publication.isSearchable
  }

  /// The input-observer events consumed by the reader screen.
  var tapEvents: AsyncStream<ReadiumEPUBTapZone> { tapStream }

  /// The UIKit host used by the minimal `UIViewControllerRepresentable` below.
  var viewController: UIViewController { hostViewController }

  func start() async throws {
    lifecycle.start()
  }

  func open(_ request: EPUBOpenRequest) async throws -> OpenedEPUBPublication {
    let fileURL = try validatedFileURL(for: request)

    // Every Readium failure below is classified into the frozen four-case boundary, which discards
    // the original error, and `classifyOpenFailure` funnels anything it doesn't recognise into
    // `.unopenable`. The raw error and its stage are traced first so "this book never opens" stays
    // attributable.
    let began = Date()
    func elapsed() -> String { String(Int(Date().timeIntervalSince(began) * 1000)) }
    ReaderTrace.emit(
      "readium", ["stage": "begin", "file": ReaderTrace.fileValue(request.localFileURL)])
    var navigatorTarget = "none"

    do {
      let newPublication = try await retrievePublication(at: fileURL, elapsed: elapsed)
      let positions = await Self.positions(from: newPublication)
      let readingPositions = positions?.compactMap { Self.readingPosition(from: $0) }
      let positionsByResourceHref = readingPositions.map(Self.pageNumberByResourceHref) ?? [:]
      let progressionsByResourceHref =
        readingPositions.map(Self.startProgressionByResourceHref) ?? [:]
      ReaderTrace.emit(
        "readium",
        ["stage": "positions", "ms": elapsed(), "count": String(positions?.count ?? -1)])
      let serverLocator = await Self.serverLocator(for: request.initialLocation, in: newPublication)
      let progressionLocator =
        serverLocator == nil
        ? await Self.progressionLocator(for: request.initialLocation, in: newPublication) : nil
      let initialLocation = Self.resolveInitialLocation(
        for: request.initialLocation,
        positions: positions,
        progressionLocator: progressionLocator,
        serverLocator: serverLocator
      )
      navigatorTarget = initialLocation.target
      let toc = await Self.tableOfContents(from: newPublication)
      let newNavigator = try makeNavigator(
        for: newPublication, initialLocation: initialLocation.locator, preferences: request.preferences)

      ReaderTrace.emit(
        "readium",
        ["stage": "navigator", "ms": elapsed(), "target": initialLocation.target]
      )

      newNavigator.delegate = self
      let reflowable = Self.isReflowable(newPublication)

      replacePublication(with: newPublication, navigator: newNavigator)

      let opened = OpenedEPUBPublication(
        toc: Self.flattenTOC(
          toc,
          positionsByResourceHref: positionsByResourceHref,
          progressionsByResourceHref: progressionsByResourceHref),
        positions: readingPositions,
        reflowable: reflowable
      )
      openedPublication = opened
      ReaderTrace.emit(
        "readium",
        ["stage": "ready", "ms": elapsed(), "reflowable": reflowable ? "1" : "0"])
      return opened
    } catch let failure as EPUBRenderingOpenFailure {
      lifecycle.openFailed()
      throw failure
    } catch {
      // The navigator's own initialiser is the only throw that reaches here, and its error is the
      // one `classifyOpenFailure` is least likely to recognise.
      ReaderTrace.emit(
        "readium",
        [
          "stage": "navigator", "ms": elapsed(), "target": navigatorTarget,
          "error": String(describing: error),
        ]
      )
      lifecycle.openFailed()
      throw Self.classifyOpenFailure(error)
    }
  }

  private func validatedFileURL(for request: EPUBOpenRequest) throws -> FileURL {
    guard lifecycle.state != .stopped else {
      throw EPUBRenderingOpenFailure.serverFailure
    }
    if let failure = Self.localFileFailure(for: request.localFileURL) {
      lifecycle.openFailed()
      throw failure
    }
    guard let fileURL = FileURL(url: request.localFileURL) else {
      lifecycle.openFailed()
      throw EPUBRenderingOpenFailure.noEbook
    }
    return fileURL
  }

  private func retrievePublication(at fileURL: FileURL, elapsed: () -> String) async throws -> Publication {
    let asset: Asset
    switch await assetRetriever.retrieve(url: fileURL) {
    case .success(let value):
      asset = value
    case .failure(let error):
      ReaderTrace.emit(
        "readium", ["stage": "retrieve", "ms": elapsed(), "error": String(describing: error)])
      throw Self.classifyOpenFailure(error)
    }
    ReaderTrace.emit(
      "readium",
      ["stage": "retrieved", "ms": elapsed(), "format": String(describing: asset.format)])
    guard asset.format.conformsTo(.epub) else {
      ReaderTrace.emit("readium", ["stage": "format", "ms": elapsed(), "error": "not-epub"])
      throw EPUBRenderingOpenFailure.unopenable
    }

    // Expanded-resource admission, before the parser reads a single entry. A refusal is reported
    // as `.unopenable` because the frozen boundary has no case for it; the measurement that
    // failed is traced, so a refused book stays diagnosable without naming it.
    if case .container(let containerAsset) = asset,
      let refusal = await EPUBArchiveAdmissionCheck.refusal(for: containerAsset.container)
    {
      ReaderTrace.emit(
        "readium",
        ["stage": "admission", "ms": elapsed(), "refusal": String(describing: refusal)])
      throw EPUBRenderingOpenFailure.unopenable
    }

    let newPublication: Publication
    switch await opener.open(asset: asset, allowUserInteraction: false) {
    case .success(let value):
      newPublication = value
    case .failure(let error):
      ReaderTrace.emit(
        "readium", ["stage": "parse", "ms": elapsed(), "error": String(describing: error)])
      throw Self.classifyOpenFailure(error)
    }
    ReaderTrace.emit("readium", ["stage": "parsed", "ms": elapsed()])
    return newPublication
  }

  private func makeNavigator(
    for newPublication: Publication, initialLocation: Locator?, preferences requested: ReaderPreferences
  ) throws -> EPUBNavigatorViewController {
    currentPreferences = requested
    let preferences = Self.epubPreferences(
      for: requested,
      appIsDark: appIsDark
    )
    let navigatorConfiguration = EPUBNavigatorViewController.Configuration(
      preferences: preferences,
      contentInset: Self.contentInsets,
      readiumCSSRSProperties: Self.readingSystemProperties
    )
    return try EPUBNavigatorViewController(
      publication: newPublication,
      initialLocation: initialLocation,
      config: navigatorConfiguration
    )
  }

  private func replacePublication(with newPublication: Publication, navigator newNavigator: EPUBNavigatorViewController)
  {
    // Do not disturb the current publication until parsing, metadata extraction, and navigator
    // creation all succeed. This is the protocol's failed-second-open guarantee.
    closeCurrentPublication()
    publication = newPublication
    navigator = newNavigator
    lifecycle.openSucceeded()
    beginPublicationStreams()
    install(newNavigator)
    installInputObserver(on: newNavigator)
  }

  func close() async {
    guard lifecycle.state == .publicationOpen else { return }
    closeCurrentPublication()
  }

  func stop() async {
    closeCurrentPublication()
    lifecycle.stop()
  }

  func go(to position: ReadingPosition) async throws {
    guard lifecycle.state == .publicationOpen, let navigator else {
      throw ReadiumEPUBRendererError.noPublication
    }
    openMoveBracket()
    defer { closeMoveBracket() }
    guard await navigator.go(to: Self.locator(from: position), options: .none) else {
      throw ReadiumEPUBRendererError.navigationFailed
    }
  }

  func turnPage(_ direction: ReaderPageDirection) async -> Bool {
    guard lifecycle.state == .publicationOpen, let navigator else { return false }
    openMoveBracket()
    defer { closeMoveBracket() }
    // `goLeft`/`goRight` exist only as nonisolated defaults on `VisualNavigator`, so calling them
    // would carry the navigator's main-actor-isolated conformance into a nonisolated context, an
    // error under the Swift 6 language mode. `goForward`/`goBackward` and `presentation` are
    // declared on the navigator itself and stay on the main actor, so the reading-progression
    // mapping those defaults perform is applied here instead.
    let forward: Bool
    switch (direction, navigator.presentation.readingProgression) {
    case (.left, .ltr), (.right, .rtl): forward = false
    case (.right, .ltr), (.left, .rtl): forward = true
    }
    return forward
      ? await navigator.goForward(options: .none)
      : await navigator.goBackward(options: .none)
  }

  func go(toTotalProgression progression: Double) async throws {
    guard lifecycle.state == .publicationOpen, let publication, let navigator else {
      throw ReadiumEPUBRendererError.noPublication
    }
    openMoveBracket()
    defer { closeMoveBracket() }
    guard let locator = await publication.locate(progression: progression) else {
      throw ReadiumEPUBRendererError.navigationFailed
    }
    guard await navigator.go(to: locator, options: .none) else {
      throw ReadiumEPUBRendererError.navigationFailed
    }
  }

  func submit(preferences: ReaderPreferences) throws {
    guard lifecycle.state == .publicationOpen, let navigator else {
      throw ReadiumEPUBRendererError.noPublication
    }
    currentPreferences = preferences
    openMoveBracket()
    defer { closeMoveBracket(grace: ReadAlongMoveBracket.layoutGrace) }
    let mapped = Self.epubPreferences(for: preferences, appIsDark: appIsDark)
    navigator.submitPreferences(mapped)
    setBackgroundColor(for: mapped)
  }

  var appIsDark: Bool {
    appIsDarkOverride ?? (hostViewController.traitCollection.userInterfaceStyle == .dark)
  }

  /// Records the app's appearance. Call before opening; afterwards, an Auto page that changes with
  /// it is resubmitted, and nothing else is. While the scene is not active the change is held until
  /// it is: see `setSceneActive(_:)`.
  func setAppIsDark(_ isDark: Bool) {
    guard isSceneActive else {
      heldAppIsDark = isDark
      return
    }
    applyAppIsDark(isDark)
  }

  /// Backgrounding makes iOS flip the app's appearance and back to snapshot the app switcher.
  /// Readium 3.11 runs each submit's CSS script from its own task, so two submits in quick
  /// succession can reach the page in either order and leave it in the older scheme, while
  /// Readium believes the newer one is applied and ignores the same settings submitted again.
  /// Holding changes until the scene is active submits at most once, after the round trip.
  func setSceneActive(_ isActive: Bool) {
    isSceneActive = isActive
    guard isActive, let held = heldAppIsDark else { return }
    heldAppIsDark = nil
    applyAppIsDark(held)
  }

  private func applyAppIsDark(_ isDark: Bool) {
    guard appIsDarkOverride != isDark else { return }
    appIsDarkOverride = isDark
    guard currentPreferences.theme == .system, lifecycle.state == .publicationOpen else { return }
    try? submit(preferences: currentPreferences)
  }

  private func closeCurrentPublication() {
    cancelSearchState()
    clearTextElements()
    finishReadAlongMoves()
    pendingAnchorTask?.cancel()
    pendingAnchorTask = nil
    anchorRequestPosition = nil
    outboundCFICache = nil
    guard publication != nil || navigator != nil else { return }

    for token in inputObserverTokens {
      navigator?.removeObserver(token)
    }
    inputObserverTokens.removeAll()
    navigator?.delegate = nil
    hostViewController.removeChildViewController()
    navigator = nil
    publication = nil
    openedPublication = nil
    finishPublicationStreams()
    lifecycle.close()
  }

  private func beginPublicationStreams() {
    let position = Self.makeStream(ReadingPosition.self)
    positionStream = position.stream
    positionContinuation = position.continuation

    let taps = Self.makeStream(ReadiumEPUBTapZone.self)
    tapStream = taps.stream
    tapContinuation = taps.continuation
  }

  private func finishPublicationStreams() {
    positionContinuation?.finish()
    positionContinuation = nil
    tapContinuation?.finish()
    tapContinuation = nil
  }

  private func install(_ navigator: EPUBNavigatorViewController) {
    let mapped = Self.epubPreferences(for: currentPreferences, appIsDark: appIsDark)
    setBackgroundColor(for: mapped)
    hostViewController.install(navigator)
  }

  private func setBackgroundColor(for preferences: EPUBPreferences) {
    guard let color = preferences.backgroundColor?.uiColor else { return }
    hostViewController.view.backgroundColor = color
    navigator?.view.backgroundColor = color
  }

  private func installInputObserver(on navigator: EPUBNavigatorViewController) {
    let token = navigator.addObserver(
      .tap { [weak self, weak navigator] event in
        let width = navigator?.view.bounds.width ?? 0
        self?.tapContinuation?.yield(Self.tapZone(for: event.location.x, width: width))
        return false
      }
    )
    inputObserverTokens.insert(token)
  }

  private static func positions(from publication: Publication) async -> [Locator]? {
    switch await publication.positions() {
    case .success(let positions):
      return positions
    case .failure:
      return nil
    }
  }

  private static func tableOfContents(from publication: Publication) async -> [ReadiumLink] {
    switch await publication.tableOfContents() {
    case .success(let links):
      return links
    case .failure:
      return []
    }
  }

  private static func isReflowable(_ publication: Publication) -> Bool {
    switch publication.metadata.layout {
    case .fixed?: return false
    default: return true
    }
  }

  private static func makeStream<Element>(
    _ type: Element.Type
  ) -> (stream: AsyncStream<Element>, continuation: AsyncStream<Element>.Continuation) {
    var continuation: AsyncStream<Element>.Continuation!
    let stream = AsyncStream<Element>(bufferingPolicy: .bufferingNewest(1)) {
      continuation = $0
    }
    return (stream, continuation)
  }

  func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

  func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
    reportUserMoveIfUnbracketed()
    guard let position = Self.readingPosition(from: locator) else {
      ReaderTrace.emit("readium", ["stage": "position", "error": "href-bound"])
      return
    }
    positionContinuation?.yield(position)
    takeReadingAnchor(for: position, href: locator.href.string)
  }
}
