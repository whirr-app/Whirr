import ABSApi
import AppModel
import DesignSystem
import Foundation
import Persistence
import SwiftUI
import Testing

@testable import Whirr

/// Covers the search screen's presentation policies and text synchronization.
@Suite("Search view presentation")
struct SearchViewPresentationTests {

  @Test("the results list dismisses the keyboard immediately")
  func resultsListDismissesKeyboardImmediately() {
    #expect(SearchViewPresentation.resultsScrollDismissal == .immediately)
  }

  @Test("the idle list dismisses the keyboard interactively")
  func idleListDismissesKeyboardInteractively() {
    #expect(SearchViewPresentation.idleScrollDismissal == .interactively)
  }

  @Test("a recent-search row is tappable across its whole width")
  func recentRowFillsItsRow() {
    #expect(SearchViewPresentation.recentRowFillsRow)
  }

  @Test("a recent-search row exposes clear through a context menu as well as a swipe")
  func recentRowClearActionHasContextMenuAlternative() {
    #expect(SearchViewPresentation.clearRecentAction.title == SearchCopy.clearRecentsButtonTitle)
    #expect(SearchViewPresentation.clearRecentAction.role == .destructive)
  }

  @Test("a field edit the model has not seen is pushed to the model")
  func fieldEditIsPushedToTheModel() {
    #expect(SearchViewPresentation.shouldPushFieldTextToModel(fieldText: "din", modelQuery: ""))
    #expect(SearchViewPresentation.shouldPushFieldTextToModel(fieldText: "", modelQuery: "din"))
  }

  @Test("a field edit that only echoes the model's own query is not pushed back")
  func echoedFieldEditIsNotPushedToTheModel() {
    // `selectRecent` sets `query` and starts an undebounced search, then the field mirrors that
    // text. Re-entering `updateQuery` would cancel that search and restart it behind the 300 ms
    // debounce, adding a delay a keystroke does not have.
    #expect(
      SearchViewPresentation.shouldPushFieldTextToModel(
        fieldText: "dinniman", modelQuery: "dinniman") == false)
  }

  // MARK: - Page margin

  @Test("Search uses the Home and Podcasts browse margin, not a rule of its own")
  func searchPageInsetMatchesTheBrowseRoots() {
    for width in stride(from: CGFloat(0), through: 3000, by: 125) {
      for sizeClass in [UserInterfaceSizeClass.compact, .regular, nil] {
        #expect(
          SearchViewPresentation.pageInset(availableWidth: width, horizontalSizeClass: sizeClass)
            == HomePodcastsBrowseLayout.pageInset(
              availableWidth: width, horizontalSizeClass: sizeClass))
      }
    }
  }

  // MARK: - Idle screen recents

  @Test("the idle screen shows its empty state only when there are no recents")
  func idleScreenShowsEmptyStateOnlyWithoutRecents() {
    #expect(SearchViewPresentation.showsIdleEmptyState(recents: []))
    #expect(
      SearchViewPresentation.showsIdleEmptyState(
        recents: [makeRecent(query: "Gaiman")])
        == false)
  }

  @Test("the idle empty state uses one short prompt over a quiet search watermark")
  func idleEmptyStatePresentation() {
    #expect(SearchViewPresentation.idleWatermarkPointSize > 100)
    #expect(SearchViewPresentation.idleWatermarkOpacity < 0.15)
  }

  @Test("the clear-all recents control appears only when recents exist")
  func clearAllRecentsControlOnlyWhenRecentsExist() {
    #expect(SearchViewPresentation.showsClearRecents(recents: []) == false)
    #expect(SearchViewPresentation.showsClearRecents(recents: [makeRecent(query: "Gaiman")]))
  }

  // MARK: - Per-section load-more

  @Test("the load-more control appears only for sections reporting hasMore, and reflects in-progress paging")
  func loadMoreControlReflectsSectionState() {
    let hasMoreSection = SearchSection(
      kind: .book, rows: [makeRow(kind: .book, entityID: "b1", title: "Ocean")], hasMore: true)
    let settledSection = SearchSection(
      kind: .podcast,
      rows: [makeRow(kind: .podcast, entityID: "p1", title: "Show", mediaCategory: .podcast)],
      hasMore: false)

    #expect(SearchViewPresentation.showsLoadMore(for: hasMoreSection))
    #expect(SearchViewPresentation.showsLoadMore(for: settledSection) == false)

    #expect(SearchViewPresentation.isLoadingMore(section: .book, loadingSections: [.book]))
    #expect(SearchViewPresentation.isLoadingMore(section: .book, loadingSections: []) == false)
    #expect(SearchViewPresentation.isLoadingMore(section: .podcast, loadingSections: [.book]) == false)
  }

  // MARK: - Sections

  @Test("empty sections are omitted")
  func sectionOrderOmitsEmptySections() {
    let bookSection = SearchSection(
      kind: .book, rows: [makeRow(kind: .book, entityID: "b1", title: "Ocean")], hasMore: false)
    let episodeSection = SearchSection(
      kind: .episode, rows: [makeRow(kind: .episode, entityID: "e1", title: "Ep")], hasMore: false)
    let emptyAuthorSection = SearchSection(kind: .author, rows: [], hasMore: false)
    let sections = [bookSection, emptyAuthorSection, episodeSection]

    let ordered = SearchViewPresentation.orderedSections(sections)

    #expect(ordered.map(\.kind) == [.book, .episode])
    #expect(ordered.map { SearchCopy.sectionTitle(for: $0.kind) } == ["Books", "Episodes"])
  }

  @Test("the view preserves the promoted order resolved by Core")
  func orderedSectionsPreservesResolvedOrder() {
    let authorSection = SearchSection(
      kind: .author, rows: [makeRow(kind: .author, entityID: "a1", title: "Murakami")],
      hasMore: false)
    let seriesSection = SearchSection(
      kind: .series, rows: [makeRow(kind: .series, entityID: "s1", title: "Murakami")],
      hasMore: false)
    let bookSection = SearchSection(
      kind: .book, rows: [makeRow(kind: .book, entityID: "b1", title: "A Book")], hasMore: false)

    let ordered = SearchViewPresentation.orderedSections(
      [authorSection, seriesSection, bookSection])

    #expect(ordered.map(\.kind) == [.author, .series, .book])
  }

  // MARK: - Card lines

  @Test("a book in a series puts the series on its own line and the author, unlabelled, below it")
  func bookInASeriesGetsASeriesLineAndAnAuthorLine() {
    let row = makeRow(
      kind: .book, entityID: "b1", title: "The Gate of the Feral Gods", subtitle: "Matt Dinniman",
      matchReason: SearchMatchReason(field: "author", text: "Matt Dinniman"),
      seriesName: "Dungeon Crawler Carl #6")
    let lines = SearchViewPresentation.cardLines(for: row, showTitles: [:])
    #expect(lines.title == "The Gate of the Feral Gods")
    #expect(lines.series == "Dungeon Crawler Carl #6")
    #expect(lines.contributorCandidates == ["Matt Dinniman"])
    #expect(
      lines.metaArrangements == [
        ["Dungeon Crawler Carl #6", "Matt Dinniman"], ["Dungeon Crawler Carl #6 · Matt Dinniman"],
      ])
  }

  @Test("a book with no series has only its contributor below the title")
  func bookWithoutASeriesGivesTheContributorBothLines() {
    let row = makeRow(kind: .book, entityID: "b1", title: "Ocean", subtitle: "Neil Gaiman")
    let lines = SearchViewPresentation.cardLines(for: row, showTitles: [:])
    #expect(lines.series == nil)
    #expect(lines.contributorCandidates == ["Neil Gaiman"])
    #expect(lines.metaArrangements == [["Neil Gaiman"]])

    // A series stored as empty text is "no series", not a series called "".
    let blank = makeRow(
      kind: .book, entityID: "b2", title: "Ocean", subtitle: "Neil Gaiman", seriesName: "   ")
    #expect(SearchViewPresentation.cardLines(for: blank, showTitles: [:]).series == nil)
  }

  @Test("a series match shows the series once, on its own line, never as a labelled reason")
  func seriesMatchIsNotRepeated() {
    let row = makeRow(
      kind: .book, entityID: "b1", title: "The Gate of the Feral Gods", subtitle: "Matt Dinniman",
      matchReason: SearchMatchReason(field: "seriesName", text: "Dungeon Crawler Carl #6"),
      seriesName: "Dungeon Crawler Carl #6")
    let lines = SearchViewPresentation.cardLines(for: row, showTitles: [:])
    #expect(lines.series == "Dungeon Crawler Carl #6")
    #expect(lines.contributorCandidates == ["Matt Dinniman"])
  }

  @Test("a match on another field leads the contributor line, with the author as its fallback")
  func otherFieldMatchLeadsWithTheAuthorAsFallback() {
    let row = makeRow(
      kind: .book, entityID: "b1", title: "Ocean", subtitle: "Neil Gaiman",
      matchReason: SearchMatchReason(field: "narrator", text: "Rob Inglis"))
    #expect(
      SearchViewPresentation.cardLines(for: row, showTitles: [:]).contributorCandidates
        == ["Narrator: Rob Inglis", "Neil Gaiman"])
  }

  @Test("a long contributor list offers a condensed form after the full one")
  func longContributorListOffersACondensedForm() {
    let authors =
      "Jonathan P. Wyatt, Robin N. Illingworth, Colin A. Graham, Kerstin Hogg, Colin Robertson, "
      + "Michael Clancy"
    let row = makeRow(
      kind: .book, entityID: "b1", title: "Oxford Handbook of Emergency Medicine",
      subtitle: authors, seriesName: "Oxford Medical Handbooks")
    #expect(
      SearchViewPresentation.cardLines(for: row, showTitles: [:]).contributorCandidates
        == [authors, "Jonathan P. Wyatt and 5 others"])

    let narrated = makeRow(
      kind: .book, entityID: "b2", title: "World War Z", subtitle: "Max Brooks",
      matchReason: SearchMatchReason(field: "narratorName", text: "Alan Alda, Mark Hamill"))
    #expect(
      SearchViewPresentation.cardLines(for: narrated, showTitles: [:]).contributorCandidates
        == [
          "Narrator: Alan Alda, Mark Hamill", "Narrator: Alan Alda and 1 other", "Max Brooks",
        ])
  }

  @Test("a condensed author list leads with the author the query matched")
  func condensedListLeadsWithTheMatchedAuthor() {
    let row = makeRow(
      kind: .book, entityID: "b1", title: "Handbook",
      subtitle: "Jonathan P. Wyatt, Colin A. Graham, Kerstin Hogg",
      matchReason: SearchMatchReason(field: "authors", text: "Colin A. Graham"))
    #expect(
      SearchViewPresentation.cardLines(for: row, showTitles: [:]).contributorCandidates.last
        == "Colin A. Graham and 2 others")
  }

  @Test("a single contributor has no condensed form")
  func singleContributorHasNoCondensedForm() {
    #expect(SearchViewPresentation.condensedContributors("Neil Gaiman") == nil)
    #expect(SearchViewPresentation.condensedContributors("A, B") == "A and 1 other")
  }

  @Test("a row with no author still draws a contributor line")
  func rowWithoutAnAuthorStillHasAContributorLine() {
    let row = makeRow(kind: .book, entityID: "b1", title: "Ocean")
    let candidates = SearchViewPresentation.cardLines(for: row, showTitles: [:])
      .contributorCandidates
    #expect(candidates.count == 1)
    #expect(candidates.first?.isEmpty == false)
  }

  @Test("author and series rows name their kind on the contributor line")
  func entityRowsNameTheirKind() {
    let author = makeRow(kind: .author, entityID: "a1", title: "James Islington")
    let lines = SearchViewPresentation.cardLines(for: author, showTitles: [:])
    #expect(lines.title == "James Islington")
    #expect(lines.series == nil)
    #expect(lines.contributorCandidates == ["Author"])
  }

  @Test("a book's spoken label reads its title, series and full contributor line")
  func bookAccessibilityLabelReadsEveryLine() {
    let row = makeRow(
      kind: .book, entityID: "b1", title: "The Gate of the Feral Gods", subtitle: "Matt Dinniman",
      seriesName: "Dungeon Crawler Carl #6")
    #expect(
      SearchViewPresentation.displayAccessibilityLabel(for: row, showTitles: [:])
        == "The Gate of the Feral Gods, Dungeon Crawler Carl #6, Matt Dinniman")
  }

  @Test("separate series and contributor lines come first, then the two folded onto one line")
  func metaArrangementsTrySeparateLinesBeforeFolding() {
    let lines = SearchCardLines(title: "T", series: "S", contributorCandidates: ["A", "A2"])
    #expect(lines.metaArrangements == [["S", "A"], ["S", "A2"], ["S · A"], ["S · A2"]])
  }

  @Test("a title stops at three lines")
  func titleStopsAtThreeLines() {
    #expect(SearchViewPresentation.cardLongTitleLineCount == 3)
  }

  // MARK: - The incompleteness annotation

  /// Say nothing until the fan-out has settled and something is genuinely missing. A local-first
  /// result must never show an "offline" notice while the server is answering.
  @Test("no annotation while the fan-out is still in flight, and none when it succeeded")
  func noBannerWhileAwaitingOrComplete() {
    #expect(SearchViewPresentation.resultsBanner(for: .awaitingServer) == nil)
    #expect(SearchViewPresentation.resultsBanner(for: .complete) == nil)
  }

  @Test("a settled incompleteness is annotated, and says which kind it is")
  func settledIncompletenessIsAnnotated() {
    let partial = SearchViewPresentation.resultsBanner(for: .partial(failedLibraries: 1))
    let unreachable = SearchViewPresentation.resultsBanner(for: .unreachable)

    #expect(partial?.isEmpty == false)
    #expect(unreachable?.isEmpty == false)
    // The causes differ: a library that 404s is not the device being offline, so the copy
    // must differ too.
    #expect(partial != unreachable)
  }

  /// The count stays out of the copy: "2 of your libraries" invites "which two?", which this
  /// screen cannot answer.
  @Test("the partial annotation reads the same however many libraries failed")
  func partialAnnotationDoesNotCountLibraries() {
    let one = SearchViewPresentation.resultsBanner(for: .partial(failedLibraries: 1))
    #expect(one == SearchViewPresentation.resultsBanner(for: .partial(failedLibraries: 7)))
  }

  // MARK: - Close matches

  @Test("a complete close-match set is captioned as approximate, naming the query")
  func closeMatchesBannerNamesTheQuery() {
    #expect(
      SearchViewPresentation.closeMatchesBanner(query: " gaimn ", completeness: .complete)
        == "No exact matches for “gaimn” — showing close matches.")
    #expect(
      SearchViewPresentation.closeMatchesBanner(query: "gaimn", completeness: .awaitingServer)
        == "No exact matches for “gaimn” — showing close matches.")
  }

  /// The close-match caption and a completeness caveat can both be true. Neither may replace
  /// the other, or a set found offline would read as the best of everything.
  @Test("an incomplete close-match set says both things, close match first")
  func closeMatchesBannerComposesCompleteness() {
    let closeMatchLine = "No exact matches for “gaimn” — showing close matches."
    for completeness in [
      SearchModel.ResultsCompleteness.partial(failedLibraries: 2), .unreachable,
    ] {
      let caveat = SearchViewPresentation.resultsBanner(for: completeness)
      #expect(caveat != nil)
      #expect(
        SearchViewPresentation.closeMatchesBanner(query: "gaimn", completeness: completeness)
          == "\(closeMatchLine) \(caveat ?? "")")
    }
  }

  // MARK: - Entity routes

  @Test("an author row and a series row produce entity routes, not item-detail routes")
  func authorAndSeriesRowsProduceEntityRoutes() {
    let authorRow = makeRow(kind: .author, entityID: "a1", title: "Neil Gaiman")
    let seriesRow = makeRow(kind: .series, entityID: "s1", title: "Discworld")

    #expect(SearchViewPresentation.route(for: authorRow) == .author(id: "a1", libraryID: "lib"))
    #expect(SearchViewPresentation.route(for: seriesRow) == .series(id: "s1", libraryID: "lib"))
    #expect(SearchViewPresentation.route(for: authorRow) != .itemDetail(itemID: "a1"))
    #expect(SearchViewPresentation.route(for: seriesRow) != .itemDetail(itemID: "s1"))

    let bookRow = makeRow(kind: .book, entityID: "b1", title: "Ocean")
    #expect(SearchViewPresentation.route(for: bookRow) == nil)
  }

  // MARK: - Episodes show their show, and read differently from a show row

  @Test("episode rows show their show's name and are visually distinguishable from show rows")
  func episodeRowsShowTheirShow() {
    let episodeRow = makeRow(
      kind: .episode, entityID: "ep1", parentItemID: "show1", title: "Episode Title")
    #expect(
      SearchViewPresentation.episodeShowName(for: episodeRow, showTitles: ["show1": "The Daily"])
        == "The Daily")
    // No resolved title yet (server has not answered, or show not known locally). Never blank.
    #expect(SearchViewPresentation.episodeShowName(for: episodeRow, showTitles: [:]).isEmpty == false)

    let showRow = makeRow(kind: .podcast, entityID: "show1", title: "The Daily", mediaCategory: .podcast)
    #expect(SearchViewPresentation.artworkMarks(for: episodeRow) != SearchViewPresentation.artworkMarks(for: showRow))
  }

  @Test("a numbered episode row draws its title bare and leads its show line with the number")
  func numberedEpisodeRowMovesItsNumberToTheShowLine() {
    let titles = ["show1": "The Rest Is Politics: US"]
    let numbered = makeRow(
      kind: .episode, entityID: "ep1", parentItemID: "show1", title: "247. Why It Will Backfire")

    #expect(SearchViewPresentation.displayTitle(for: numbered) == "Why It Will Backfire")
    let lines = SearchViewPresentation.cardLines(for: numbered, showTitles: titles)
    #expect(lines.title == "Why It Will Backfire")
    #expect(lines.series == nil)
    #expect(lines.contributorCandidates == ["Ep 247 · The Rest Is Politics: US"])
    #expect(
      SearchViewPresentation.displayAccessibilityLabel(for: numbered, showTitles: titles)
        == "Why It Will Backfire, Episode 247, The Rest Is Politics: US")
    // Matching keeps the raw title.
    #expect(numbered.title == "247. Why It Will Backfire")

    let plain = makeRow(
      kind: .episode, entityID: "ep2", parentItemID: "show1", title: "10 Things I Learned")
    #expect(SearchViewPresentation.displayTitle(for: plain) == "10 Things I Learned")
    #expect(
      SearchViewPresentation.cardLines(for: plain, showTitles: titles).contributorCandidates
        == ["The Rest Is Politics: US"])
  }

  @Test("a numbered title on a non-episode row is left whole")
  func numberedTitleOnABookRowIsLeftWhole() {
    let book = makeRow(kind: .book, entityID: "b1", title: "12. Rules for Life", subtitle: "Author")
    #expect(SearchViewPresentation.displayTitle(for: book) == "12. Rules for Life")
    #expect(SearchViewPresentation.cardLines(for: book, showTitles: [:]).title == "12. Rules for Life")
  }

  // MARK: - Prefetcher indices are global, not per-section

  @Test("the artwork prefetcher's ordered ids span every section, not just one")
  func flattenedCoverItemIDsSpanAllSections() {
    let bookRow1 = makeRow(kind: .book, entityID: "b1", title: "One")
    let bookRow2 = makeRow(kind: .book, entityID: "b2", title: "Two")
    let podcastRow = makeRow(kind: .podcast, entityID: "p1", title: "Show", mediaCategory: .podcast)
    let authorRow = makeRow(kind: .author, entityID: "a1", title: "Author")
    let sections = [
      SearchSection(kind: .book, rows: [bookRow1, bookRow2], hasMore: false),
      SearchSection(kind: .podcast, rows: [podcastRow], hasMore: false),
      SearchSection(kind: .author, rows: [authorRow], hasMore: false),
    ]

    let coverIDs = SearchViewPresentation.flattenedCoverItemIDs(sections)

    // Continuous across the book and podcast sections; the author row (no artwork) is skipped
    // rather than resetting the index back to zero for the next section.
    #expect(coverIDs == ["b1", "b2", "p1"])
  }

  // MARK: - Item-row media glyph, driven by `mediaCategory`

  @Test("an ebook row exposes the ebook symbol")
  func ebookRowExposesEbookSymbol() {
    let row = makeRow(kind: .book, entityID: "b1", title: "Ocean", mediaCategory: .ebook)
    #expect(SearchViewPresentation.symbolName(for: row) == MediaKindBadge.ebook.symbolName)
  }

  @Test("a nil-category book row falls back to the audiobook glyph")
  func nilCategoryBookRowFallsBackToAudiobookGlyph() {
    let row = makeRow(kind: .book, entityID: "b1", title: "Ocean", mediaCategory: nil)
    #expect(SearchViewPresentation.symbolName(for: row) == MediaKindBadge.audiobook.symbolName)
  }

  @Test("an audiobook row with a readable EPUB carries the dual-format badge")
  func dualFormatBookRowCarriesDualBadge() {
    let row = makeRow(
      kind: .book, entityID: "b1", title: "Ocean", mediaCategory: .audiobook,
      hasReadableEbook: true)
    let badge = SearchViewPresentation.mediaBadge(for: row)
    #expect(badge?.kind == .audiobookAndEbook)
    #expect(badge?.label == "Audiobook and eBook")
  }

  @Test("item rows mark their cover with the media kind, as Library does; episodes carry no mark")
  func itemRowsMarkTheirCoverWithTheMediaKind() {
    let book = makeRow(
      kind: .book, entityID: "b1", title: "Ocean", mediaCategory: .audiobook,
      hasReadableEbook: true)
    let show = makeRow(kind: .podcast, entityID: "p1", title: "Show", mediaCategory: .podcast)
    let episode = makeRow(kind: .episode, entityID: "e1", parentItemID: "p1", title: "Episode")
    #expect(SearchViewPresentation.artworkMarks(for: book) == CoverArtworkMarks(mediaKind: .audiobookAndEbook))
    #expect(SearchViewPresentation.artworkMarks(for: show) == CoverArtworkMarks(mediaKind: .podcast))
    #expect(SearchViewPresentation.artworkMarks(for: episode) == .none)
  }

  @Test("a podcast row exposes the podcast symbol")
  func podcastRowExposesPodcastSymbol() {
    let row = makeRow(kind: .podcast, entityID: "p1", title: "Show", mediaCategory: .podcast)
    #expect(SearchViewPresentation.symbolName(for: row) == MediaKindBadge.podcast.symbolName)
  }

  /// An episode found by search must offer what an episode found anywhere else offers. Search
  /// reaches the menu through the same `.itemContextMenu` as every other list, so this pins the
  /// identity triple it hands over. An episode keyed by its own id alone, or with the wrong
  /// category, would silently fall back to a book's menu.
  @Test func episodeResultMenuMatchesCanonicalList() {
    let episode = makeRow(
      kind: .episode, entityID: "ep-1", parentItemID: "show-1", title: "Episode One")
    let menu = SearchViewPresentation.contextMenu(for: episode)

    #expect(menu?.itemID == "show-1", "playback and downloads are keyed by show + episode")
    #expect(menu?.episodeID == "ep-1")
    #expect(menu?.category == .podcast)
    #expect(
      ItemMediaCapability.derive(
        category: menu!.category, hasReadableEbook: menu!.hasReadableEbook) == .podcast)

    // `.episodeList` is the default surface and the one a search hit belongs to. It spans shows,
    // so nothing is suppressed except the placement-gated server pair, which belongs only to the
    // show screen and the episode card.
    #expect(
      ItemContextMenuPresentation.podcastEpisodeEntries(
        downloadAction: .download, surface: .episodeList, queueAvailability: .both)
        == PodcastShowPresentation.episodeActions(
          status: .notDownloaded, isAvailableOnServer: true, surface: .episodeList))
    #expect(
      PodcastShowPresentation.suppressedActions(on: .episodeList)
        == [.saveToServer, .removeFromServer])
  }

  /// A show hit raises the show menu, not an episode one. `contextMenu(for:)` distinguishes
  /// `.podcast` from `.episode` to get this right.
  @Test func showResultRaisesTheShowMenuNotAnEpisodeMenu() {
    let show = makeRow(kind: .podcast, entityID: "show-1", title: "A Show")
    let menu = SearchViewPresentation.contextMenu(for: show)

    // A nil `episodeID` on a `.podcast` capability routes the menu to the show pair, not the
    // episode sections.
    #expect(menu?.episodeID == nil)
    #expect(
      ItemMediaCapability.derive(
        category: menu!.category, hasReadableEbook: menu!.hasReadableEbook) == .podcast)
  }

  // MARK: - Episode results open the card, falling back to the show push

  @Test func episodeResultResolvesToTheEpisodeCard() {
    let row = makeRow(kind: .episode, entityID: "ep-1", parentItemID: "show-1", title: "Episode One")
    let ref = SearchViewPresentation.episodeRef(for: row)
    #expect(ref?.itemID == "show-1")
    #expect(ref?.episodeID == "ep-1")
  }

  @Test func nonEpisodeRowsNeverResolveToAnEpisodeRef() {
    let show = makeRow(kind: .podcast, entityID: "show-1", title: "A Show")
    let book = makeRow(kind: .book, entityID: "b1", title: "Ocean")
    #expect(SearchViewPresentation.episodeRef(for: show) == nil)
    #expect(SearchViewPresentation.episodeRef(for: book) == nil)
  }

  @Test func offlineDimmingNamesBooksAndEpisodesButNeverShows() {
    let book = makeRow(kind: .book, entityID: "b1", title: "Ocean", mediaCategory: .ebook)
    let episode = makeRow(kind: .episode, entityID: "ep-1", parentItemID: "show-1", title: "One")
    let show = makeRow(kind: .podcast, entityID: "show-1", title: "A Show")

    #expect(
      SearchViewPresentation.offlineTitle(for: book)
        == OfflineTitle(itemID: "b1", category: .ebook))
    #expect(
      SearchViewPresentation.offlineTitle(for: episode)
        == OfflineTitle(itemID: "show-1", episodeID: "ep-1"))
    #expect(SearchViewPresentation.offlineTitle(for: show) == nil)
  }

  /// When an episode row cannot yet identify both its show and itself, `episodeRef(for:)` yields
  /// nothing and the caller falls back to the show push from `itemSummary(for:)`. That push cannot
  /// be represented when the show itself is unknown.
  @Test func searchEpisodeFallsBackToShowWhenUnresolvable() {
    let missingParent = makeRow(kind: .episode, entityID: "ep-1", parentItemID: nil, title: "Ep")
    #expect(SearchViewPresentation.episodeRef(for: missingParent) == nil)
    #expect(SearchViewPresentation.itemSummary(for: missingParent) == nil)

    let emptyEntityID = makeRow(kind: .episode, entityID: "", parentItemID: "show-1", title: "Ep")
    #expect(SearchViewPresentation.episodeRef(for: emptyEntityID) == nil)
    let fallback = SearchViewPresentation.itemSummary(for: emptyEntityID)
    #expect(fallback?.serverItemId == "show-1")
    #expect(fallback?.category == .podcast)
  }

  /// Selection prepares the detail palette under the summary's cover revision. Without the row's
  /// `serverUpdatedAt`, that key matches neither the saved palette nor the cached thumbnail, so
  /// the detail page opens on the neutral fallback.
  @Test(arguments: [SearchResultKind.book, .podcast, .episode])
  func itemSummaryKeepsTheRowsCoverRevision(kind: SearchResultKind) throws {
    let row = makeRow(
      kind: kind, entityID: "e1", parentItemID: "show-1", title: "Ocean",
      serverUpdatedAt: Date(timeIntervalSince1970: 1_700_000_000))
    let summary = try #require(SearchViewPresentation.itemSummary(for: row))
    #expect(summary.artworkRevision == row.artworkRevision)
    #expect(summary.artworkRevision != .unversioned)
  }

  private func makeRecent(query: String) -> RecentSearchQuery {
    RecentSearchQuery(normalizedQuery: query.lowercased(), displayQuery: query, lastUsedAt: .now)
  }

  private func makeRow(
    kind: SearchResultKind,
    entityID: String,
    parentItemID: String? = nil,
    title: String,
    subtitle: String? = nil,
    matchReason: SearchMatchReason? = nil,
    mediaCategory: ItemMediaCategory? = nil,
    hasReadableEbook: Bool = false,
    seriesName: String? = nil,
    serverUpdatedAt: Date? = nil
  ) -> SearchResultRow {
    SearchResultRow(
      kind: kind, entityID: entityID, parentItemID: parentItemID, title: title, subtitle: subtitle,
      matchReason: matchReason, mediaCategory: mediaCategory, hasReadableEbook: hasReadableEbook,
      seriesName: seriesName,
      libraryID: "lib", serverUpdatedAt: serverUpdatedAt)
  }
}
