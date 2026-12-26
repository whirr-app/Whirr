import AppModel
import DesignSystem
import ReaderCore
import SwiftUI
import Testing
import UIKit

@testable import Whirr

@Suite("Reader presentation")
@MainActor
struct ReaderPresentationTests {
  @Test("tap zones map center to chrome and edges to page turns")
  func tapZonesMapToReaderIntents() {
    #expect(ReaderPresentation.intent(for: .left) == .turnPage(.left))
    #expect(ReaderPresentation.intent(for: .center) == .toggleChrome)
    #expect(ReaderPresentation.intent(for: .right) == .turnPage(.right))
  }

  @Test("reader intents carry ReaderCore screen-side directions")
  func readerIntentsCarryReaderCoreDirections() {
    let left: ReaderCore.ReaderPageDirection = .left
    #expect(ReaderPresentation.intent(for: .left) == .turnPage(left))
  }

  @Test("reader themes map explicitly between ReaderCore and DesignSystem")
  func readerThemeMappingIsExplicit() {
    #expect(ReaderPresentation.designTheme(for: ReaderPreferences(theme: .light), appScheme: .dark) == .light)
    #expect(ReaderPresentation.designTheme(for: ReaderPreferences(theme: .sepia), appScheme: .dark) == .sepia)
    #expect(ReaderPresentation.designTheme(for: ReaderPreferences(theme: .dark), appScheme: .light) == .dark)

    #expect(ReaderPresentation.coreTheme(for: DesignSystem.ReaderTheme.light) == .light)
    #expect(ReaderPresentation.coreTheme(for: DesignSystem.ReaderTheme.sepia) == .sepia)
    #expect(ReaderPresentation.coreTheme(for: DesignSystem.ReaderTheme.dark) == .dark)
  }

  @Test("text alignments map explicitly between ReaderCore and DesignSystem")
  func readerAlignmentMappingIsExplicit() {
    for alignment in ReaderCore.ReaderTextAlignment.allCases {
      #expect(
        ReaderPresentation.coreAlignment(for: ReaderPresentation.designAlignment(for: alignment))
          == alignment)
    }
    #expect(
      ReaderPresentation.designAlignment(for: ReaderCore.ReaderTextAlignment.justify) == .justify)
    #expect(ReaderPresentation.coreAlignment(for: DesignSystem.ReaderTextAlignment.left) == .left)
  }

  @Test("Auto shows the daytime page while the app is light and Dark while it is dark")
  func autoResolvesFromTheAppAppearance() {
    let lightDay = ReaderPreferences(theme: .system)
    let sepiaDay = ReaderPreferences(theme: .system, autoDayTheme: .sepia)

    #expect(ReaderPresentation.designTheme(for: lightDay, appScheme: .light) == .light)
    #expect(ReaderPresentation.designTheme(for: lightDay, appScheme: .dark) == .dark)
    #expect(ReaderPresentation.designTheme(for: sepiaDay, appScheme: .light) == .sepia)
    #expect(ReaderPresentation.designTheme(for: sepiaDay, appScheme: .dark) == .dark)
  }

  @Test("Auto tracks scene changes while the reader window keeps its own appearance")
  func autoTracksSceneChangesUnderWindowOverride() async throws {
    try await withKeyWindow(bounds: CGRect(x: 0, y: 0, width: 390, height: 844)) { scope in
      let scene = try #require(scope.window.windowScene)
      let hadOverride = scene.traitOverrides.contains(UITraitUserInterfaceStyle.self)
      let original = scene.traitCollection.userInterfaceStyle
      defer {
        if hadOverride {
          scene.traitOverrides.userInterfaceStyle = original
        } else {
          scene.traitOverrides.remove(UITraitUserInterfaceStyle.self)
        }
      }

      scene.traitOverrides.userInterfaceStyle = .light
      scope.window.overrideUserInterfaceStyle = .light
      let preferences = ReaderPreferences(theme: .system, autoDayTheme: .sepia)
      var theme: DesignSystem.ReaderTheme?
      let host = scope.host(
        Color.clear.background {
          DeviceInterfaceStyleReader { style in
            theme = ReaderPresentation.designTheme(for: preferences, appScheme: style)
          }
          .frame(width: 0, height: 0)
        })
      host.view.layoutIfNeeded()
      #expect(theme == .sepia)

      scene.traitOverrides.userInterfaceStyle = .dark
      host.view.layoutIfNeeded()
      #expect(theme == .dark)
      scene.traitOverrides.userInterfaceStyle = .light
      host.view.layoutIfNeeded()
      #expect(theme == .sepia)
    }
  }

  /// SwiftUI applies a presented reader's preferred scheme to the window scene's trait overrides on
  /// device, which pins the scene and stops it reporting system changes. Auto's window scheme always
  /// equals the app's, so an Auto reader must not claim the window at all.
  @Test("an Auto reader leaves the window to the app; a fixed theme claims it")
  func autoReaderLeavesTheWindowScheme() {
    let auto = ReaderPreferences(theme: .system, autoDayTheme: .sepia)
    #expect(ReaderPresentation.windowTheme(for: auto, appScheme: .light) == nil)
    #expect(ReaderPresentation.windowTheme(for: auto, appScheme: .dark) == nil)
    #expect(ReaderPresentation.windowTheme(for: ReaderPreferences(theme: .sepia), appScheme: .dark) == .sepia)
    #expect(ReaderPresentation.windowTheme(for: ReaderPreferences(theme: .dark), appScheme: .light) == .dark)
  }

  @Test("an Auto reader keeps Auto through an appearance edit")
  func autoReaderKeepsAutoThroughADraftRoundTrip() {
    // Supersedes RV.12's decision 3, under which any edit pinned the resolved swatch.
    let stored = ReaderPreferences(theme: .system, autoDayTheme: .sepia)
    let draftTheme = ReaderPresentation.designTheme(for: stored, appScheme: .dark)
    let draftDay = ReaderPresentation.designDayTheme(for: stored.autoDayTheme)

    #expect(ReaderPresentation.coreTheme(for: draftTheme, isAuto: true) == .system)
    #expect(ReaderPresentation.coreDayTheme(for: draftDay) == .sepia)
    #expect(ReaderPresentation.coreTheme(for: draftTheme, isAuto: false) == .dark)
  }

  @Test("the daytime page maps explicitly, and only to Light or Sepia")
  func daytimePageMappingIsExplicit() {
    for day in ReaderAutoDayTheme.allCases {
      #expect(ReaderPresentation.coreDayTheme(for: ReaderPresentation.designDayTheme(for: day)) == day)
    }
    #expect(ReaderPresentation.designDayTheme(for: .sepia) == .sepia)
    #expect(ReaderPresentation.coreDayTheme(for: DesignSystem.ReaderTheme.dark) == .light)
  }

  @Test("the reader declares the same window scheme the shell resolves for it")
  func readerWindowSchemeMatchesTheShellResolution() {
    // Sepia is a reading surface, not a dark appearance: the status bar has to stay dark-on-light.
    #expect(ReaderPresentation.windowScheme(for: DesignSystem.ReaderTheme.light) == .light)
    #expect(ReaderPresentation.windowScheme(for: DesignSystem.ReaderTheme.sepia) == .light)
    #expect(ReaderPresentation.windowScheme(for: DesignSystem.ReaderTheme.dark) == .dark)

    // The cover declares its own scheme because a presenting view's preference does not reach a
    // full-screen cover's status bar; the two must never disagree.
    for theme in DesignSystem.ReaderTheme.allCases {
      #expect(
        CoverAmbientPresentation.windowColorScheme(
          appPreference: .dark, presentedReaderTheme: theme)
          == ReaderPresentation.windowScheme(for: theme))
    }
  }

  @Test("the status bar follows the reader chrome")
  func statusBarFollowsReaderChrome() {
    #expect(ReaderPresentation.isStatusBarHidden(chromeVisible: true) == false)
    #expect(ReaderPresentation.isStatusBarHidden(chromeVisible: false))
  }

  @Test("the reader menu offers search only for a searchable book")
  func readerMenuFollowsSearchability() {
    #expect(
      ReaderPresentation.menuActions(isSearchable: true)
        == [.contents, .search])
    #expect(
      ReaderPresentation.menuActions(isSearchable: false)
        == [.contents])
  }

  @Test("Listen from here follows search when the book's audio is on the phone")
  func readerMenuOffersListenFromHereWithTheAudio() {
    #expect(
      ReaderPresentation.menuActions(
        isSearchable: true, canListenFromHere: true)
        == [.contents, .search, .listenFromHere])
    #expect(
      ReaderPresentation.menuActions(
        isSearchable: false, canListenFromHere: true)
        == [.contents, .listenFromHere])
  }

  @Test("Read Along follows Listen from here, offered only when the reader can follow the audio")
  func readerMenuOffersReadAlongAfterListenFromHere() {
    #expect(
      ReaderPresentation.menuActions(
        isSearchable: true, canListenFromHere: true,
        canReadAlong: true)
        == [.contents, .search, .listenFromHere, .readAlong])
    #expect(
      ReaderPresentation.menuActions(
        isSearchable: false, canListenFromHere: true,
        canReadAlong: true)
        == [.contents, .listenFromHere, .readAlong])
    #expect(ReaderMenuAction.readAlong.accessibilityIdentifier == "reader.readAlong")
  }

  @Test("the typography sample shows only on a full-height customise page")
  func typographySampleNeedsTheFullHeightCustomisePage() {
    #expect(ReaderPresentation.showsTypographySample(level: .customise, detent: .large))
    // At half height the page itself is in view above the sheet, and a pinned sample would take
    // nearly all of the sheet's height from the controls.
    #expect(ReaderPresentation.showsTypographySample(level: .customise, detent: .medium) == false)
    #expect(ReaderPresentation.showsTypographySample(level: .essentials, detent: .large) == false)
  }

  @Test("every reader menu action keeps its accessibility identifier")
  func readerMenuActionsKeepTheirIdentifiers() {
    #expect(ReaderMenuAction.contents.accessibilityIdentifier == ReaderAccessibilityID.toc)
    #expect(ReaderMenuAction.search.accessibilityIdentifier == ReaderAccessibilityID.search)
    #expect(
      ReaderMenuAction.listenFromHere.accessibilityIdentifier
        == ReaderAccessibilityID.listenFromHere)
  }

  @Test("closing restores the app theme before dismissing the reader cover")
  func closingRestoresAppThemeBeforeDismissingCover() {
    var events: [String] = []

    ReaderPresentation.dismiss(
      onThemeChange: { theme in events.append(theme == nil ? "app-theme" : "reader-theme") },
      dismissCover: { events.append("dismiss") })

    #expect(events == ["app-theme", "dismiss"])
  }

  @Test("the appearance panel's controls are namespaced under the App-owned prefix")
  func appearanceControlIdentifiersAreNamespaced() {
    let suffixes = [
      ReaderAppearanceControls.fontRowIdentifierSuffix,
      ReaderAppearanceControls.fontSizeIdentifierSuffix,
      ReaderAppearanceControls.themesIdentifierSuffix,
      ReaderAppearanceControls.layoutIdentifierSuffix,
      ReaderAppearanceControls.lineSpacingIdentifierSuffix,
      ReaderAppearanceControls.marginsIdentifierSuffix,
      ReaderAppearanceControls.readingModeIdentifierSuffix,
      ReaderAppearanceControls.autoDayThemeIdentifierSuffix,
    ]
    let identifiers = suffixes.map(ReaderAccessibilityID.appearanceControl)

    #expect(Set(identifiers).count == suffixes.count)
    for identifier in identifiers {
      #expect(identifier.hasPrefix("\(ReaderAccessibilityID.appearancePanel)."))
    }
    // The panels' headers are the system's own navigation bars now, so the only identified
    // surfaces left are the two sheets and the control panel inside one of them.
    #expect(
      Set([
        ReaderAccessibilityID.appearancePanel, ReaderAccessibilityID.appearanceSheet,
        ReaderAccessibilityID.tocSheet, ReaderAccessibilityID.searchSheet,
      ]).count == 4)
  }

  @Test("reader accessibility order includes chrome, page, and VoiceOver turns")
  func accessibilityContractIsComplete() {
    #expect(
      ReaderAccessibilityID.order == [
        ReaderAccessibilityID.screen,
        ReaderAccessibilityID.back,
        ReaderAccessibilityID.menu,
        ReaderAccessibilityID.toc,
        ReaderAccessibilityID.search,
        ReaderAccessibilityID.appearance,
        ReaderAccessibilityID.page,
        ReaderAccessibilityID.progress,
      ])
    #expect(ReaderAccessibilityID.previousPage != ReaderAccessibilityID.nextPage)
    #expect(ReaderPresentation.isFullScreenCover == true)
  }
}

@Suite("Reader presentation relay")
struct ReaderPresentationRelayTests {
  private static func item(_ id: String) -> ReaderPresentationItem {
    ReaderPresentationItem(itemID: id, title: id, category: .ebook)
  }

  @Test("with no card standing the reader is raised straight away")
  func withoutACardTheReaderIsRaisedImmediately() {
    var relay = ReaderPresentationRelay()

    let immediate = relay.request(Self.item("a"), itemDetailPresented: false)

    #expect(immediate == Self.item("a"))
    #expect(relay.pending == nil)
  }

  @Test("Read from the regular-width card parks the reader until the card has gone")
  func readFromTheCardWaitsForItsDismissal() {
    var relay = ReaderPresentationRelay()

    #expect(relay.request(Self.item("a"), itemDetailPresented: true) == nil)
    #expect(relay.pending == Self.item("a"))
    #expect(relay.itemDetailDismissed() == Self.item("a"))
  }

  @Test("a released reader is not raised again by the next card's dismissal")
  func aReleasedReaderIsNotRaisedTwice() {
    var relay = ReaderPresentationRelay()

    _ = relay.request(Self.item("a"), itemDetailPresented: true)
    _ = relay.itemDetailDismissed()

    #expect(relay.pending == nil)
    #expect(relay.itemDetailDismissed() == nil)
  }

  @Test("dismissing a card nobody read from raises nothing")
  func anOrdinaryCardDismissalRaisesNothing() {
    var relay = ReaderPresentationRelay()

    #expect(relay.itemDetailDismissed() == nil)
  }

  @Test("only the last Read is honoured, and it never survives an immediate one")
  func theLastRequestWins() {
    var relay = ReaderPresentationRelay()

    _ = relay.request(Self.item("a"), itemDetailPresented: true)
    _ = relay.request(Self.item("b"), itemDetailPresented: true)
    #expect(relay.itemDetailDismissed() == Self.item("b"))

    _ = relay.request(Self.item("c"), itemDetailPresented: true)
    #expect(relay.request(Self.item("d"), itemDetailPresented: false) == Self.item("d"))
    #expect(relay.pending == nil)
  }
}
