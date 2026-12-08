import DesignSystem
import SwiftUI
import Testing
import UIKit

@testable import Whirr

/// Search result cards with iOS fonts. At standard text sizes every card is one height, whatever its
/// title, series or contributor line holds, because the text box is reserved up front. At
/// accessibility sizes a card grows to fit its text instead of cutting it off.
@MainActor
@Suite("Search result card height")
struct SearchResultCardHeightTests {
  private static let width: CGFloat = 361
  private static let threeLineTitle =
    "The Hundred-Year-Old Man Who Climbed Out of the Window and Disappeared"
  private static let overlongTitle =
    "The Raj Quartet: The Jewel in the Crown, The Day of the Scorpion, The Towers of Silence "
    + "& A Division of the Spoils"

  @Test(
    "short and long cards are one height at standard text sizes",
    arguments: [DynamicTypeSize.xSmall, .large, .xxxLarge])
  func everyCardIsOneHeight(size: DynamicTypeSize) {
    let short = height(of: card(title: "Dune", series: nil, contributor: "Frank Herbert"), size: size)
    let long = height(
      of: card(
        title: Self.threeLineTitle, series: "Hundred-Year-Old Man #1",
        contributor: "Jonas Jonasson"),
      size: size)
    let entity = height(of: card(title: "James Islington", series: nil, contributor: "Author"), size: size)
    #expect(short == long, "\(short) vs \(long) at \(size)")
    #expect(short == entity, "\(short) vs \(entity) at \(size)")
  }

  @Test("a downloaded card's badge does not change its height")
  func badgeDoesNotChangeHeight() {
    let plain = height(of: card(title: "Dune", series: "Dune #1", contributor: "Frank Herbert"), size: .large)
    let badged = height(
      of: card(title: "Dune", series: "Dune #1", contributor: "Frank Herbert", badged: true),
      size: .large)
    #expect(plain == badged)
  }

  @Test("at standard text sizes a title past three lines stops at three")
  func overlongTitleStopsAtThreeLines() {
    let short = height(of: card(title: "Dune", series: nil, contributor: "Frank Herbert"), size: .large)
    let overlong = height(
      of: card(title: Self.overlongTitle, series: nil, contributor: "Paul Scott"), size: .large)
    #expect(short == overlong)
  }

  @Test(
    "at accessibility text sizes a card grows to fit its whole title",
    arguments: [DynamicTypeSize.accessibility1, .accessibility3])
  func accessibilitySizesGrowToFitTheTitle(size: DynamicTypeSize) {
    let short = height(of: card(title: "Dune", series: nil, contributor: "Frank Herbert"), size: size)
    let long = height(
      of: card(
        title: Self.threeLineTitle, series: "Hundred-Year-Old Man #1",
        contributor: "Jonas Jonasson"),
      size: size)
    let overlong = height(
      of: card(title: Self.overlongTitle, series: nil, contributor: "Paul Scott"), size: size)
    #expect(short < long, "\(short) vs \(long) at \(size)")
    #expect(long < overlong, "\(long) vs \(overlong) at \(size)")
  }

  @Test("at default text the reserved lines, not the cover, set the height")
  func textSetsTheHeightAtDefaultSize() {
    let measured = height(of: card(title: "Dune", series: nil, contributor: "Frank Herbert"), size: .large)
    #expect(measured > SearchResultCard<Color, EmptyView>.coverSize)
  }

  @Test("accessibility text sizes stack the cover above the text; standard sizes do not")
  func accessibilitySizesStack() {
    #expect(SearchResultCard<Color, EmptyView>.stacksCover(at: .accessibility1))
    #expect(SearchResultCard<Color, EmptyView>.stacksCover(at: .xxxLarge) == false)
    let stacked = height(
      of: card(title: "Dune", series: nil, contributor: "Frank Herbert"), size: .accessibility1)
    #expect(stacked > SearchResultCard<Color, EmptyView>.coverSize * 2)
  }

  private func height(of view: some View, size: DynamicTypeSize) -> CGFloat {
    let host = UIHostingController(
      rootView: view.frame(width: Self.width).environment(\.dynamicTypeSize, size))
    return host.sizeThatFits(in: CGSize(width: Self.width, height: .greatestFiniteMagnitude)).height
  }

  @ViewBuilder
  private func card(
    title: String, series: String?, contributor: String, badged: Bool = false
  ) -> some View {
    let lines = SearchCardLines(
      title: title, series: series, contributorCandidates: [contributor])
    if badged {
      SearchResultCard(lines: lines) {
        Color.gray
      } accessory: {
        Image(systemName: "checkmark.circle.fill")
          .frame(width: RowBadgeStyle.iconSlotSize, height: RowBadgeStyle.iconSlotSize)
      }
    } else {
      SearchResultCard(lines: lines) {
        Color.gray
      } accessory: {
        EmptyView()
      }
    }
  }
}
