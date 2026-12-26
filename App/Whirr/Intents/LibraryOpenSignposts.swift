import AppModel
import SwiftUI
import os

/// The screen an open should end on, without its display data.
enum LibraryOpenScreen: Equatable {
  case book(String)
  case show(String)
  case episode(String, String)
  case creator(AuthorSeriesModel.Target)

  /// The only description of an open that reaches a trace. A literal by type, so a name, id or
  /// query cannot get into one.
  var kind: StaticString {
    switch self {
    case .book: "book"
    case .show: "show"
    case .episode: "episode"
    case .creator(let target): target.isSeriesDestination ? "series" : "author"
    }
  }
}

/// Times a Spotlight or Siri open from the scene taking it to its screen being useful.
/// `LibraryOpen.resolve`, `.read` and `.delivery` cover the stages before that.
///
/// A screen that was already showing never appears again, so its intervals stay open. The next open
/// abandons them. An appearance is not proof that a frame was displayed: read these with a video.
@MainActor
final class LibraryOpenSignposts {
  static let shared = LibraryOpenSignposts()

  enum Milestone: CaseIterable {
    case appeared, titled, populated

    var name: StaticString {
      switch self {
      case .appeared: "LibraryOpen.appeared"
      case .titled: "LibraryOpen.titled"
      case .populated: "LibraryOpen.populated"
      }
    }
  }

  private var screen: LibraryOpenScreen?
  private(set) var outstanding: Set<Milestone> = []
  private var intervals: [Milestone: OSSignpostIntervalState] = [:]

  /// `nil` for a search, which has no screen of its own to wait for.
  func consumed(_ screen: LibraryOpenScreen?) {
    self.screen = screen
    intervals = [:]
    outstanding = screen == nil ? [] : Set(Milestone.allCases)
    guard let screen else { return }
    for milestone in Milestone.allCases {
      intervals[milestone] = CleanRoomPerformanceSignposts.beginInterval(milestone.name, note: screen.kind)
    }
  }

  func reached(_ milestone: Milestone, on screen: LibraryOpenScreen) {
    guard screen == self.screen, outstanding.remove(milestone) != nil else { return }
    CleanRoomPerformanceSignposts.endInterval(milestone.name, state: intervals.removeValue(forKey: milestone))
  }
}

extension View {
  /// `isTitled` once the screen names the right thing, `isPopulated` once its first content is up.
  func libraryOpenMilestones(_ screen: LibraryOpenScreen, isTitled: Bool, isPopulated: Bool) -> some View {
    onAppear { LibraryOpenSignposts.shared.reached(.appeared, on: screen) }
      .onChange(of: isTitled, initial: true) { _, isTitled in
        if isTitled { LibraryOpenSignposts.shared.reached(.titled, on: screen) }
      }
      .onChange(of: isPopulated, initial: true) { _, isPopulated in
        if isPopulated { LibraryOpenSignposts.shared.reached(.populated, on: screen) }
      }
  }
}
