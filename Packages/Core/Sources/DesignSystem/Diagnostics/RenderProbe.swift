#if DEBUG
  import SwiftUI

  /// Counts body runs by name, for tests that budget how often a view rebuilds while audio plays.
  ///
  /// A view opts in with `@Environment(\.renderProbe) private var renderProbe` and a first body
  /// line `let _ = renderProbe?.count("Name")`, both inside `#if DEBUG`. Outside a test the value is
  /// nil and never changes, so it adds no invalidation. A modifier cannot do this: SwiftUI skips a
  /// modifier whose inputs are unchanged, so it would not see every body run.
  @MainActor
  public final class RenderProbe {
    public private(set) var counts: [String: Int] = [:]
    /// Every name that has run since the probe was made, kept across `reset()`, so a test can tell
    /// a view that stayed still from one that never rendered.
    public private(set) var rendered: Set<String> = []

    public init() {}

    public func count(_ name: String) {
      counts[name, default: 0] += 1
      rendered.insert(name)
    }

    public func runs(of name: String) -> Int { counts[name, default: 0] }

    /// Clears the counts, not `rendered`.
    public func reset() { counts = [:] }
  }

  extension EnvironmentValues {
    @Entry public var renderProbe: RenderProbe? = nil
  }
#endif
