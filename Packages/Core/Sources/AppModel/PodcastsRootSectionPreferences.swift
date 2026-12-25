import Foundation

/// The effective order and hidden set of a Podcasts root scope, resolved from its two stored
/// strings. The one rule both the root and its Settings screen read, so they can never disagree.
///
/// Each stored value is optional because absence and an empty string mean different things: an
/// absent key is "never chosen" and takes the scope's defaults, while a stored empty hidden list is
/// a listener who chose to show everything. Callers must read with `string(forKey:)`, never
/// `?? ""`, or that distinction is lost.
///
/// The two keys sync independently, so either can exist without the other:
/// - neither: the scope's `defaultOrder` with its `defaultHidden` set;
/// - visibility only: the order this scope showed before its defaults changed
///   (`legacyDefaultOrder`), so a listener who only hid sections sees no reshuffle;
/// - order only: that order with nothing hidden, as before default-hidden sections existed;
/// - both: exactly what is stored.
public struct PodcastsRootSectionPreferences: Sendable, Equatable {
  public let scope: PodcastsRootSectionScope
  /// Every section of the scope, in the reader's order.
  public let order: [PodcastsRootSection]
  public let hidden: Set<PodcastsRootSection>

  public static func resolve(
    storedOrder: String?,
    storedHidden: String?,
    scope: PodcastsRootSectionScope
  ) -> PodcastsRootSectionPreferences {
    let orderSource =
      storedOrder
      ?? (storedHidden == nil
        ? PodcastsRootSectionOrder.stored(scope.defaultOrder)
        : PodcastsRootSectionOrder.stored(scope.legacyDefaultOrder))
    let hidden: Set<PodcastsRootSection>
    switch (storedOrder, storedHidden) {
    case (_, let stored?): hidden = PodcastsRootSectionVisibility.hidden(in: stored, scope: scope)
    case (nil, nil): hidden = scope.defaultHidden
    case (.some, nil): hidden = []
    }
    return PodcastsRootSectionPreferences(
      scope: scope,
      order: PodcastsRootSectionOrder.ordered(in: orderSource, scope: scope),
      hidden: hidden)
  }

  /// The sections the root draws, in order, before any per-section content check.
  public var visibleSections: [PodcastsRootSection] {
    order.filter { hidden.contains($0) == false }
  }

  public func isVisible(_ section: PodcastsRootSection) -> Bool {
    hidden.contains(section) == false
  }

  /// Both values to persist on any edit. Writing the untouched key too is what stops a first drag
  /// from revealing a default-hidden section, or a first toggle from reshuffling the order.
  public var storedOrder: String { PodcastsRootSectionOrder.stored(order) }
  public var storedHidden: String { PodcastsRootSectionVisibility.stored(hidden: hidden) }

  public func setting(_ section: PodcastsRootSection, isVisible: Bool) -> Self {
    let stored = PodcastsRootSectionVisibility.updating(
      storedHidden, section: section, isVisible: isVisible, scope: scope)
    return with(hidden: PodcastsRootSectionVisibility.hidden(in: stored, scope: scope))
  }

  public func moving(fromOffsets: IndexSet, toOffset: Int) -> Self {
    with(
      order: PodcastsRootSectionOrder.moving(
        storedOrder, fromOffsets: fromOffsets, toOffset: toOffset, scope: scope))
  }

  public func stepping(_ section: PodcastsRootSection, by offset: Int) -> Self {
    with(
      order: PodcastsRootSectionOrder.stepping(
        storedOrder, section: section, by: offset, scope: scope))
  }

  public func canStep(_ section: PodcastsRootSection, by offset: Int) -> Bool {
    PodcastsRootSectionOrder.canStep(storedOrder, section: section, by: offset, scope: scope)
  }

  private func with(order stored: String) -> Self {
    PodcastsRootSectionPreferences(
      scope: scope, order: PodcastsRootSectionOrder.ordered(in: stored, scope: scope),
      hidden: hidden)
  }

  private func with(hidden: Set<PodcastsRootSection>) -> Self {
    PodcastsRootSectionPreferences(scope: scope, order: order, hidden: hidden)
  }
}
