import AppModel
import SwiftUI
import TestSupport
import Testing

@testable import Whirr

/// Spotlight, Siri and deep links replace a section's whole path. A screen of the same kind already
/// at that depth must give way to the new one, not carry on showing its old model.
@MainActor
@Suite("Pushed route identity", .timeLimit(.minutes(1)))
struct PushedRouteScreenTests {
  @Observable final class Path {
    var routes: [NavigationModel.Route]
    init(_ routes: [NavigationModel.Route]) { self.routes = routes }
  }

  final class Shown {
    var route: NavigationModel.Route?
    var models = 0
  }

  /// Holds its model as every pushed screen does.
  private struct Screen: View {
    let route: NavigationModel.Route
    let shown: Shown
    @State private var model = DeferredModel<Model>()

    final class Model {
      let route: NavigationModel.Route
      init(_ route: NavigationModel.Route) { self.route = route }
    }

    var body: some View {
      let model = model.resolve {
        shown.models += 1
        return Model(route)
      }
      shown.route = model.route
      return Text(verbatim: "\(model.route)")
    }
  }

  private struct Host: View {
    @Bindable var path: Path
    let shown: Shown

    var body: some View {
      NavigationStack(path: $path.routes) {
        Text(verbatim: "Root")
          .navigationDestination(for: NavigationModel.Route.self) { route in
            PushedRouteScreen(route: route) { Screen(route: route, shown: shown) }
          }
      }
    }
  }

  @Test(
    "a replaced path shows the new route's screen",
    arguments: [
      [NavigationModel.Route.author(id: "a", libraryID: "l"), .author(id: "b", libraryID: "l")],
      [.series(id: "a", libraryID: "l"), .series(id: "b", libraryID: "l")],
      [.itemDetail(itemID: "a"), .itemDetail(itemID: "b")],
      [.podcastShow(itemID: "a"), .podcastShow(itemID: "b")],
    ])
  func replacedPathShowsTheNewRoute(_ routes: [NavigationModel.Route]) async {
    await withKeyWindow(bounds: CGRect(x: 0, y: 0, width: 393, height: 852)) { scope in
      let path = Path([routes[0]])
      let shown = Shown()
      scope.host(Host(path: path, shown: shown))
      _ = await awaitCondition("the first screen") {
        scope.window.layoutIfNeeded()
        return shown.route == routes[0]
      }

      path.routes = [routes[1]]
      _ = await awaitCondition("the replacing screen") {
        scope.window.layoutIfNeeded()
        return shown.route == routes[1]
      }
    }
  }

  /// A seed is display data. The same route arriving with one must not rebuild the screen.
  @Test("a new seed keeps the screen")
  func aNewSeedKeepsTheScreen() async {
    await withKeyWindow(bounds: CGRect(x: 0, y: 0, width: 393, height: 852)) { scope in
      let path = Path([.seriesName(name: "Saga")])
      let shown = Shown()
      scope.host(Host(path: path, shown: shown))
      _ = await awaitCondition("the first screen") { shown.models == 1 }
      path.routes = [.seriesName(name: "Saga", authorSeed: "Author")]
      await awaitQuiescence("no second model") {
        scope.window.layoutIfNeeded()
        return "\(shown.models)"
      }
      #expect(shown.models == 1)
    }
  }
}
