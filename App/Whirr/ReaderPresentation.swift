import AppModel
import DesignSystem
import ReaderCore
import SwiftUI

/// The actions behind the reader's toolbar menu, in menu order.
enum ReaderMenuAction: Hashable, CaseIterable {
  case contents
  case search
  /// Plays the book's audio from the first word on screen.
  case listenFromHere
  /// Follows the audio over the page.
  case readAlong

  var systemImage: String {
    switch self {
    case .contents: "list.bullet"
    case .search: "magnifyingglass"
    case .listenFromHere: "headphones"
    case .readAlong: "text.book.closed"
    }
  }

  var accessibilityIdentifier: String {
    switch self {
    case .contents: ReaderAccessibilityID.toc
    case .search: ReaderAccessibilityID.search
    case .listenFromHere: ReaderAccessibilityID.listenFromHere
    case .readAlong: ReaderAccessibilityID.readAlong
    }
  }
}

enum ReaderTapIntent: Equatable {
  case toggleChrome
  case turnPage(ReaderPageDirection)
}

/// App-side translation and semantic contracts for the reader composition. The two ReaderTheme
/// enums are qualified at their call sites: ReaderCore owns persisted preferences, while
/// DesignSystem owns the three visual palettes.
enum ReaderPresentation {
  static let isFullScreenCover = true

  /// Returns the presenting window to the app's own appearance before the cover starts revealing
  /// it. Waiting for `onDisappear` or `fullScreenCover`'s `onDismiss` leaves the reader's scheme on
  /// the underlying shell for the first frame of the dismissal transition.
  static func dismiss(
    onThemeChange: (DesignSystem.ReaderTheme?) -> Void,
    dismissCover: () -> Void,
    leaveReader: () -> Void = {}
  ) {
    onThemeChange(nil)
    // This helper runs before the full-screen cover begins dismissing, ahead of ReaderView's
    // onDisappear, so the borrowed screen level is restored before the library is revealed.
    leaveReader()
    dismissCover()
  }

  static func isStatusBarHidden(chromeVisible: Bool) -> Bool {
    chromeVisible == false
  }

  /// Keeps the track and readout clear of the glass capsule's rounded ends.
  static let railCapsuleInset: CGFloat = 18

  /// The customise page's sample stands in for a page the full-height sheet covers. At half
  /// height the page shows above the sheet, so the sample would only crowd out the controls.
  static func showsTypographySample(
    level: ReaderAppearanceLevel, detent: PresentationDetent
  ) -> Bool {
    level == .customise && detent == .large
  }

  static func menuActions(
    isSearchable: Bool, canListenFromHere: Bool = false,
    canReadAlong: Bool = false
  ) -> [ReaderMenuAction] {
    var actions: [ReaderMenuAction] = isSearchable ? [.contents, .search] : [.contents]
    if canListenFromHere { actions.append(.listenFromHere) }
    if canReadAlong { actions.append(.readAlong) }
    return actions
  }

  static func intent(for zone: ReadiumEPUBTapZone) -> ReaderTapIntent {
    switch zone {
    case .left: return .turnPage(.left)
    case .center: return .toggleChrome
    case .right: return .turnPage(.right)
    }
  }

  /// The page the reader shows. `appScheme` is the app's effective appearance, never the reader
  /// window's own: that follows this value, so reading it back would pin Auto to its last answer.
  static func designTheme(
    for preferences: ReaderPreferences, appScheme: ColorScheme
  ) -> DesignSystem.ReaderTheme {
    switch preferences.resolvedTheme(appIsDark: appScheme == .dark) {
    case .light, .system: return .light
    case .sepia: return .sepia
    case .dark: return .dark
    }
  }

  /// The stored theme for the panel's draft: Auto stays `.system` whatever page it resolved to.
  static func coreTheme(
    for theme: DesignSystem.ReaderTheme, isAuto: Bool
  ) -> ReaderCore.ReaderTheme {
    isAuto ? .system : coreTheme(for: theme)
  }

  static func designDayTheme(for day: ReaderAutoDayTheme) -> DesignSystem.ReaderTheme {
    switch day {
    case .light: return .light
    case .sepia: return .sepia
    }
  }

  /// Only Light and Sepia are daytime pages; anything else falls back to Light.
  static func coreDayTheme(for theme: DesignSystem.ReaderTheme) -> ReaderAutoDayTheme {
    theme == .sepia ? .sepia : .light
  }

  /// The window appearance a reading theme asks for. The reader applies this itself, because a
  /// `preferredColorScheme` on the presenting view never reaches a full-screen cover's status bar,
  /// which stays on the app's stored appearance, so a light page would keep white glyphs.
  /// The theme the reader claims for the window, or `nil` to leave the window to the app. A claimed
  /// scheme pins the window scene's appearance, which then stops reporting system changes, so Auto
  /// claims nothing: its page always resolves to the app's own scheme anyway.
  static func windowTheme(
    for preferences: ReaderPreferences, appScheme: ColorScheme
  ) -> DesignSystem.ReaderTheme? {
    guard preferences.theme != .system else { return nil }
    return designTheme(for: preferences, appScheme: appScheme)
  }

  static func windowScheme(for theme: DesignSystem.ReaderTheme) -> ColorScheme {
    switch theme {
    case .light, .sepia: return .light
    case .dark: return .dark
    }
  }

  static func coreTheme(for theme: DesignSystem.ReaderTheme) -> ReaderCore.ReaderTheme {
    switch theme {
    case .light: return .light
    case .sepia: return .sepia
    case .dark: return .dark
    }
  }

  static func designAlignment(
    for alignment: ReaderCore.ReaderTextAlignment
  ) -> DesignSystem.ReaderTextAlignment {
    switch alignment {
    case .publisherDefault: return .publisherDefault
    case .left: return .left
    case .justify: return .justify
    }
  }

  static func coreAlignment(
    for alignment: DesignSystem.ReaderTextAlignment
  ) -> ReaderCore.ReaderTextAlignment {
    switch alignment {
    case .publisherDefault: return .publisherDefault
    case .left: return .left
    case .justify: return .justify
    }
  }

  static func designFont(for family: ReaderCore.ReaderFontFamily) -> DesignSystem.ReaderFontFamily {
    switch family {
    case .publisherDefault: return .publisher
    case .serif: return .serif
    case .sansSerif: return .sansSerif
    case .monospaced: return .monospaced
    case .openDyslexic: return .openDyslexic
    }
  }

  static func coreFont(for family: DesignSystem.ReaderFontFamily) -> ReaderCore.ReaderFontFamily {
    switch family {
    case .publisher: return .publisherDefault
    case .serif: return .serif
    case .sansSerif: return .sansSerif
    case .monospaced: return .monospaced
    case .openDyslexic: return .openDyslexic
    }
  }

}

enum ReaderAccessibilityID {
  static let screen = "reader.screen"
  static let back = "reader.back"
  static let menu = "reader.menu"
  static let toc = "reader.toc"
  static let search = "reader.search"
  static let appearance = "reader.appearance"
  static let page = "reader.page"
  static let progress = "reader.progress"
  static let appearanceSheet = "reader.appearanceSheet"
  static let tocSheet = "reader.tocSheet"
  static let searchSheet = "reader.searchSheet"
  static let finishOffer = "reader.finishOffer"
  static let returnOffer = "reader.returnOffer"
  static let listenFromHere = "reader.listenFromHere"
  static let pickUpBanner = "reader.pickUp"
  static let readAlong = "reader.readAlong"
  static let readAlongPill = "reader.readAlong.pill"
  static let readAlongPlayPause = "reader.readAlong.playPause"
  static let readAlongResume = "reader.readAlong.resume"
  static let readAlongClose = "reader.readAlong.close"
  static let previousPage = "reader.previousPage"
  static let nextPage = "reader.nextPage"

  static let appearancePanel = "reader.appearance.panel"

  static func tocRow(_ index: Int) -> String { "reader.toc.row.\(index)" }

  static func searchRow(_ index: Int) -> String { "reader.search.row.\(index)" }

  /// The panel's own controls are namespaced by DesignSystem from this prefix, so App keeps
  /// ownership of the namespace without DesignSystem owning any copy.
  static func appearanceControl(_ suffix: String) -> String { "\(appearancePanel).\(suffix)" }

  static let order = [screen, back, menu, toc, search, appearance, page, progress]
}
