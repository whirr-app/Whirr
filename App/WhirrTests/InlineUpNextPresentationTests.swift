import CoreGraphics
import DesignSystem
import Testing

@testable import Whirr

@Suite("Inline Up Next presentation")
struct InlineUpNextPresentationTests {

  @Test("a tall phone or tablet at standard text sizes shows the queue inline")
  func placementUsesAvailableHeightAndTextSize() {
    #expect(
      InlineUpNextPresentation.placement(
        widthClass: .compact, isCompactHeight: false, isAccessibilitySize: false) == .inline)
    #expect(
      InlineUpNextPresentation.placement(
        widthClass: .compact, isCompactHeight: true, isAccessibilitySize: false) == .sheet)
    #expect(
      InlineUpNextPresentation.placement(
        widthClass: .regular, isCompactHeight: false, isAccessibilitySize: false) == .inline)
    #expect(
      InlineUpNextPresentation.placement(
        widthClass: .compact, isCompactHeight: false, isAccessibilitySize: true) == .sheet)
  }

  @Test("short regular pages and accessibility text keep the sheet")
  func tabletFallback() {
    for height: CGFloat in [669, 699, 700, 900] {
      let placement = InlineUpNextPresentation.placement(
        widthClass: .regular, isCompactHeight: false, isAccessibilitySize: false, pageHeight: height)
      #expect(placement == (height < 700 ? .sheet : .inline))
      #expect(
        InlineUpNextPresentation.placement(
          widthClass: .regular, isCompactHeight: false, isAccessibilitySize: true, pageHeight: height) == .sheet)
    }
  }

  @Test("wide players share space with the queue and narrow windows use a thumbnail")
  func tabletColumns() {
    for width: CGFloat in [1000, 1194, 1376, 1600] {
      let page = CGSize(width: width, height: 820)
      let column = InlineUpNextPresentation.playerColumn(page: page, regular: true) ?? 0
      #expect(column >= 280 && column <= 464)
      #expect(column * 1.5 >= 420)
      #expect(InlineUpNextPresentation.playerColumn(page: page, regular: false) == nil)
    }
    for page in [CGSize(width: 999, height: 768), CGSize(width: 1024, height: 1366)] {
      #expect(InlineUpNextPresentation.playerColumn(page: page, regular: true) == nil)
    }
    #expect(InlineUpNextPresentation.tabletHeader.artworkSize == 88)
  }

  @Test("the Next surface keeps the player's hue and separates from pale canvases")
  func cardColour() {
    let blue = WhirrRGBColor(0.40, 0.58, 0.79)
    let fill = InlineUpNextPresentation.cardFill(background: blue, light: true)
    #expect(fill.blue > fill.green && fill.green > fill.red)
    #expect(fill.red > blue.red)
    #expect(contrastRatio(fill, WhirrRGBColor(0, 0, 0)) >= 4.5)
    let white = WhirrRGBColor(1, 1, 1)
    #expect(InlineUpNextPresentation.cardFill(background: white, light: true).red < 1)
    let dark = WhirrRGBColor(0.1, 0.12, 0.16)
    let darkFill = InlineUpNextPresentation.cardFill(background: dark, light: false)
    #expect(darkFill.red > dark.red)
    #expect(contrastRatio(darkFill, white) >= 4.5)
  }

  @Test("one flag drives exactly one presentation")
  func oneFlagDrivesExactlyOnePresentation() {
    for placement in [InlineUpNextPresentation.Placement.inline, .sheet] {
      #expect(
        InlineUpNextPresentation.isSheetPresented(isShowingUpNext: false, placement: placement)
          == false)
      #expect(
        InlineUpNextPresentation.isInlineShown(isShowingUpNext: false, placement: placement)
          == false)
      let sheet = InlineUpNextPresentation.isSheetPresented(
        isShowingUpNext: true, placement: placement)
      let inline = InlineUpNextPresentation.isInlineShown(
        isShowingUpNext: true, placement: placement)
      #expect(sheet != inline)
      #expect(inline == (placement == .inline))
    }
  }

  @Test("the inline queue mounts on first open, survives closing, and leaves with the inline placement")
  func inlineQueueStaysMountedOnceOpened() {
    let keeps = InlineUpNextPresentation.keepsInlineQueueMounted
    #expect(keeps(false, false, .inline) == false)
    #expect(keeps(false, true, .inline))
    #expect(keeps(true, false, .inline))
    #expect(keeps(true, true, .inline))
    // The sheet takes the same model; a hidden inline copy would present its alerts twice.
    #expect(keeps(true, false, .sheet) == false)
    #expect(keeps(true, true, .sheet) == false)
  }

  @Test("a wide page's queue column sits right of the player column, the same open or closed")
  func queueFrameBesideThePlayer() throws {
    for width: CGFloat in [1000, 1194, 1376, 1600] {
      let page = CGSize(width: width, height: 900)
      let region = CGSize(width: width, height: 640)
      let column = try #require(InlineUpNextPresentation.playerColumn(page: page, regular: true))
      let frame = InlineUpNextPresentation.queueFrame(
        region: region, page: page, regular: true, header: InlineUpNextPresentation.tabletHeader)
      let pair = column / InlineUpNextPresentation.playerShare + InlineUpNextPresentation.columnGap
      #expect(abs(frame.width - (pair - column - InlineUpNextPresentation.columnGap)) < 0.001)
      #expect(abs(frame.minX - ((width - pair) / 2 + column + InlineUpNextPresentation.columnGap)) < 0.001)
      #expect(abs(frame.maxX - (width + pair) / 2) < 0.001)
      #expect(frame.minY == 0 && frame.height == region.height)
      #expect(frame.width <= ExpandedPlayerLayoutPresentation.regularColumnMaximum)
    }
  }

  @Test("a narrow or upright page's queue fills the region under the header")
  func queueFrameUnderTheHeader() {
    let header = InlineUpNextPresentation.tabletHeader
    let upright = InlineUpNextPresentation.queueFrame(
      region: CGSize(width: 1024, height: 900), page: CGSize(width: 1024, height: 1366),
      regular: true, header: header)
    #expect(upright.width == ExpandedPlayerLayoutPresentation.regularColumnMaximum)
    #expect(upright.midX == 512)
    #expect(upright.minY == header.height && upright.maxY == 900)

    let phone = InlineUpNextPresentation.queueFrame(
      region: CGSize(width: 402, height: 500), page: CGSize(width: 402, height: 874),
      regular: false, header: InlineUpNextPresentation.header)
    let headerHeight = InlineUpNextPresentation.header.height
    #expect(phone == CGRect(x: 0, y: headerHeight, width: 402, height: 500 - headerHeight))
  }

  @Test("the quick action toggles the queue")
  func quickActionToggles() {
    var isShowing = false
    InlineUpNextPresentation.toggle(&isShowing)
    #expect(isShowing)
    InlineUpNextPresentation.toggle(&isShowing)
    #expect(isShowing == false)
  }

  @Test("only the sheet freezes the committed identity; closing either reconciles")
  func onlyTheSheetFreezesIdentity() {
    #expect(InlineUpNextPresentation.freezesCommittedIdentity(.sheet))
    #expect(InlineUpNextPresentation.freezesCommittedIdentity(.inline) == false)
  }

  @Test("the header is exactly as tall as its thumbnail and padding")
  func headerHeightIsThumbnailPlusPadding() {
    let header = InlineUpNextPresentation.header
    #expect(header.height == header.artworkSize + header.verticalPadding * 2)
    #expect(header.artworkSize >= 44)
  }

  @Test("the cover's corner radius scales down with a thumbnail and caps at the page radius")
  func cornerRadiusScalesWithCover() {
    #expect(InlineUpNextPresentation.artworkCornerRadius(coverSize: 380) == 18)
    #expect(InlineUpNextPresentation.artworkCornerRadius(coverSize: 210) == 18)
    let thumbnail = InlineUpNextPresentation.artworkCornerRadius(
      coverSize: InlineUpNextPresentation.header.artworkSize)
    #expect(thumbnail < 18)
    #expect(thumbnail >= 6)
  }
}
