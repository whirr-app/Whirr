import Foundation
import ReaderCore
import ReadiumShared
import ReadiumStreamer

/// Reads a local EPUB's text without the reader, for the listen offer.
///
/// Its own `AssetRetriever`/`PublicationOpener`, as `ReadiumTableOfContentsExtractor` has, so it
/// can never close the reader's live publication. It walks the same Content API as the renderer
/// (`ReadiumEPUBRenderer.walkTextElements(of:)`), so ids and hrefs agree. The text is returned for
/// one run and never kept here (SECURITY.md rule 20).
@MainActor
final class ReadiumBookTextExtractor: EPUBTextReading {
  private lazy var httpClient = DefaultHTTPClient(ephemeral: true)
  private lazy var assetRetriever = AssetRetriever(httpClient: httpClient)
  private lazy var parser = DefaultPublicationParser(
    httpClient: httpClient,
    assetRetriever: assetRetriever,
    pdfFactory: DefaultPDFDocumentFactory()
  )
  private lazy var opener = PublicationOpener(parser: parser)

  func textContents(
    localFileURL: URL, normalizing href: String?, place: EPUBTextPlace?,
    locating totalProgression: Double?
  ) async throws -> EPUBTextContents {
    let publication = try await open(localFileURL)
    // The navigator refuses a restricted publication when it is built; nothing here builds one,
    // so the refusal is made here.
    guard publication.isRestricted == false else { throw EPUBRenderingOpenFailure.drmProtected }

    let walked = await ReadiumEPUBRenderer.walkTextElements(of: publication)
    try Task.checkCancellation()
    let chapters: [EPUBTextChapter]
    switch await publication.tableOfContents() {
    case .success(let links):
      chapters = ReadiumEPUBRenderer.flattenTOC(links).compactMap { entry in
        entry.href.map {
          EPUBTextChapter(title: entry.title, href: ReadiumEPUBRenderer.normalizedResourceHref($0))
        }
      }
    case .failure:
      chapters = []
    }
    return EPUBTextContents(
      elements: walked.elements, chapters: chapters,
      positionHref: href.map(ReadiumEPUBRenderer.normalizedResourceHref),
      anchorElementID: await Self.placeElementID(
        place, fraction: totalProgression, in: publication, walked: walked),
      located: await Self.located(totalProgression, in: publication))
  }

  /// The resource and in-resource progression the publication's positions give a whole-book
  /// fraction.
  static func located(
    _ totalProgression: Double?, in publication: Publication
  ) async -> EPUBLocatedProgression? {
    guard let totalProgression,
      let locator = await publication.locate(progression: min(max(totalProgression, 0), 1)),
      let progression = locator.locations.progression
    else { return nil }
    return EPUBLocatedProgression(
      href: ReadiumEPUBRenderer.normalizedResourceHref(locator.href.string),
      progression: progression)
  }

  /// The walked element the place names: the anchor's block, or the server CFI's element when it
  /// resolves fresh against `fraction`. Both come from the Content API, so they share a selector.
  static func placeElementID(
    _ place: EPUBTextPlace?, fraction: Double?, in publication: Publication,
    walked: (elements: [BookTextElement], locators: [String: Locator], order: [String])
  ) async -> String? {
    switch place {
    case .anchor(let anchor):
      return await anchorElementID(anchor, in: publication, walked: walked)
    case .serverLocation(let cfi):
      guard
        let locator = await ReadiumEPUBRenderer.serverLocator(
          cfi, in: publication, fraction: fraction)
      else { return nil }
      return walkedElementID(of: locator, walked: walked)
    case nil:
      return nil
    }
  }

  /// The walked element with `locator`'s resource and selector.
  static func walkedElementID(
    of locator: Locator,
    walked: (elements: [BookTextElement], locators: [String: Locator], order: [String])
  ) -> String? {
    let href = ReadiumEPUBRenderer.normalizedResourceHref(locator.href.string)
    guard let selector = locator.locations.cssSelector else { return nil }
    return walked.order.first { id in
      guard let candidate = walked.locators[id] else { return false }
      return candidate.locations.cssSelector == selector
        && ReadiumEPUBRenderer.normalizedResourceHref(candidate.href.string) == href
    }
  }

  /// The walked element the anchor's block starts. The Content API seeks a locator carrying a
  /// `cssSelector` (it selects the start element in the parsed resource), and the first element
  /// it yields there carries the API's own full-path selector, which the walk's locators also
  /// carry. When the selector selects nothing, or an element the API does not treat as a block,
  /// the API silently starts at the resource's first element instead, so that element is checked
  /// by `verifiedAnchorElementID`. Nil when nothing verified matches.
  static func anchorElementID(
    _ anchor: ReadingAnchor?, in publication: Publication,
    walked: (elements: [BookTextElement], locators: [String: Locator], order: [String])
  ) async -> String? {
    guard let anchor, let url = AnyURL(string: anchor.href) ?? AnyURL(legacyHREF: anchor.href),
      let content = publication.content(
        from: Locator(
          href: url, mediaType: .xhtml,
          locations: .init(otherLocations: ["cssSelector": .string(anchor.cssSelector)])))
    else { return nil }
    let iterator = content.iterator()
    let href = ReadiumEPUBRenderer.normalizedResourceHref(anchor.href)
    // The first textual element from the seek; a figure or empty block yields first sometimes.
    for _ in 0..<8 {
      guard let element = try? await iterator.next() else { return nil }
      guard
        (element as? TextualContentElement)?.text?.contains(where: { $0.isLetter || $0.isNumber })
          == true
      else { continue }
      guard ReadiumEPUBRenderer.normalizedResourceHref(element.locator.href.string) == href,
        let selector = element.locator.locations.cssSelector
      else { return nil }
      let inResource = walked.order.filter { id in
        walked.locators[id].map {
          ReadiumEPUBRenderer.normalizedResourceHref($0.href.string) == href
        } ?? false
      }
      let match = inResource.first { walked.locators[$0]?.locations.cssSelector == selector }
      return verifiedAnchorElementID(
        match, firstInResource: inResource.first, savedProgression: anchor.position.progression)
    }
    return nil
  }

  /// A seek that lands on the resource's first element may have missed (see `anchorElementID`).
  /// It is believed only when the anchor was taken on the resource's first page; otherwise the
  /// listen offer falls back to the saved position rather than replaying from the chapter start.
  static func verifiedAnchorElementID(
    _ id: String?, firstInResource: String?, savedProgression: Double
  ) -> String? {
    guard let id else { return nil }
    if id == firstInResource, savedProgression > 0 { return nil }
    return id
  }

  private func open(_ localFileURL: URL) async throws -> Publication {
    if let failure = ReadiumEPUBRenderer.localFileFailure(for: localFileURL) {
      throw failure
    }
    guard let fileURL = FileURL(url: localFileURL) else {
      throw EPUBRenderingOpenFailure.noEbook
    }
    let asset: Asset
    switch await assetRetriever.retrieve(url: fileURL) {
    case .success(let value):
      asset = value
    case .failure(let error):
      throw ReadiumEPUBRenderer.classifyOpenFailure(error)
    }
    guard asset.format.conformsTo(.epub) else {
      throw EPUBRenderingOpenFailure.unopenable
    }
    switch await opener.open(asset: asset, allowUserInteraction: false) {
    case .success(let value):
      return value
    case .failure(let error):
      throw ReadiumEPUBRenderer.classifyOpenFailure(error)
    }
  }
}
