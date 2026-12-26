import AppModel
import Persistence
import SwiftUI
import TestSupport
import Testing
import UIKit

@testable import Whirr

/// The bar drops a pushed screen's principal item when the screen's root view is replaced during
/// the push, and shows it again only once the push ends. A series's books usually land mid-push.
@MainActor
@Suite("Series title during a push", .timeLimit(.minutes(1)))
struct AuthorSeriesPushTitleTests {
  @Test("the title stays in the bar when the books land mid-push")
  func titleStaysWhenBooksLandMidPush() async throws {
    try await withKeyWindow(bounds: CGRect(x: 0, y: 0, width: 393, height: 852)) { scope in
      let settled = scope.window.bounds.midX
      let gate = AsyncStream<Void>.makeStream()
      let series = AuthorSeriesModel(
        target: .seriesName(name: "Saga of the Test"), reading: GatedReading(gate: gate.stream))
      let path = Path()
      scope.host(Host(path: path, session: UIHarnessSession(), series: series))

      // From an author's page, as a tap does. Pushed from a blank page, the faulty view passed.
      path.routes = [.authorName(name: "An Author")]
      _ = await awaitCondition("the author's page") { Self.title(in: scope.window)?.isCentred(at: settled) ?? false }
      _ = await awaitQuiescence("the author's push to end") { "\(String(describing: Self.title(in: scope.window)))" }

      path.routes.append(.seriesName(name: "Saga of the Test", authorSeed: "An Author"))
      // Only the incoming title is this far right.
      _ = await awaitCondition("the title sliding in") {
        Self.title(in: scope.window).map { $0.last > settled + 110 } ?? false
      }
      gate.continuation.finish()
      _ = await awaitCondition("the books") { series.state == .loaded }

      // The push is over once the title rests in the middle of the bar. A dropped title comes back
      // there, after frames without one.
      var frames: [LitColumns?] = []
      _ = await awaitCondition("the push to end") {
        let title = Self.title(in: scope.window)
        frames.append(title)
        return title?.isCentred(at: settled) ?? false
      }
      try #require(frames.count > 3, "the push ended before the books could disturb it: \(frames)")
      #expect(!frames.contains(nil), "title columns per frame: \(frames)")
    }
  }

  @Observable final class Path { var routes: [NavigationModel.Route] = [] }

  /// The span of lit columns in the bar.
  private struct LitColumns: Equatable {
    let first: CGFloat
    let last: CGFloat

    /// Narrow enough to be one title: mid-push the span can cover the outgoing one too.
    func isCentred(at x: CGFloat) -> Bool { last - first < 200 && abs((first + last) / 2 - x) < 2 }
  }

  private struct Host: View {
    @Bindable var path: Path
    let session: UIHarnessSession
    let series: AuthorSeriesModel

    var body: some View {
      NavigationStack(path: $path.routes) {
        Color.black.ignoresSafeArea()
          .navigationDestination(for: NavigationModel.Route.self) { route in
            PushedRouteScreen(route: route) { page(for: route) }
          }
      }
      .preferredColorScheme(.dark)
    }

    private func page(for route: NavigationModel.Route) -> some View {
      AuthorSeriesView(
        makeModel: {
          if case .seriesName = route { return series }
          return AuthorSeriesModel(target: .authorName(name: "An Author"), reading: GatedReading(gate: nil))
        },
        authorSeed: "An Author", coverClient: session.coverClient, paletteService: session.paletteService,
        finishedStatus: session.finishedStatus, playback: session.playback, actions: session.actions,
        onSelectItem: { _, _, _ in }, onPresentReader: { _, _, _ in }, onSearch: { _ in }, onOpenCreator: { _ in })
    }
  }

  /// The light columns of the bar, right of the back button, or nil without any.
  /// SwiftUI draws the title, so no `UILabel` can be asked where it is.
  private static func title(in window: UIWindow) -> LitColumns? {
    let width = Int(window.bounds.width)
    let bar = Int(window.safeAreaInsets.top)..<Int(window.safeAreaInsets.top) + 54
    var bytes = [UInt8](repeating: 0, count: width * bar.upperBound * 4)
    guard
      let context = CGContext(
        data: &bytes, width: width, height: bar.upperBound, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.translateBy(x: 0, y: CGFloat(bar.upperBound))
    context.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(context)
    window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
    UIGraphicsPopContext()
    let columns = (90..<width).filter { x in bar.contains { y in bytes[(y * width + x) * 4] > 150 } }
    guard let first = columns.first, let last = columns.last else { return nil }
    return LitColumns(first: CGFloat(first), last: CGFloat(last))
  }
}

/// Answers once its gate finishes, or at once without one.
private struct GatedReading: AuthorSeriesReading {
  let gate: AsyncStream<Void>?

  func entity(kind: SearchResultKind, named name: String) async throws -> AuthorSeriesEntity? {
    if let gate { for await _ in gate {} }
    return AuthorSeriesEntity(kind: kind, entityID: "entity", name: name, libraryID: "library")
  }

  func entity(kind: SearchResultKind, entityID: String, libraryID: String?) async throws -> AuthorSeriesEntity? { nil }

  func entities(
    kind: SearchResultKind, libraryID: String?, limit: Int, offset: Int
  ) async throws -> AuthorSeriesBrowsePage {
    AuthorSeriesBrowsePage(entities: [], hasMore: false)
  }

  func items(
    kind: SearchResultKind, entityID: String, libraryID: String?, limit: Int, offset: Int
  ) async throws -> SearchPage {
    let rows = (1...19).map {
      SearchResultRow(
        kind: .book, entityID: "book-\($0)", title: "Book \($0)", subtitle: "An Author",
        mediaCategory: .ebook, seriesName: "Saga of the Test #\($0)", libraryID: "library")
    }
    return SearchPage(rows: rows, hasMore: false)
  }

  func narratorLibraryIDs() async throws -> [String] { [] }

  func items(
    narratorName: String, libraryID: String, limit: Int, offset: Int
  ) async throws -> SearchPage {
    SearchPage(rows: [], hasMore: false)
  }
}
