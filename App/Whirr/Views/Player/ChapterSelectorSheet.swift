import AppModel
import DesignSystem
import Persistence
import PlayerCore
import SwiftUI

struct ChapterSelectorSheet: View {
  enum Mode: Hashable {
    case chapters
    case bookmarks
  }

  let chapters: [PlaybackChapter]
  /// The playing chapter's index, not the playhead: see `ChapterSelectorList.currentChapterIndex`.
  let currentChapterIndex: Int?
  let isFinished: Bool
  let readListPosition: () -> Double
  /// The item's Audiobookshelf bookmarks; `nil` (an episode, a device-owned item) leaves the sheet
  /// as a chapter list with no switch.
  var bookmarksModel: AudioBookmarksModel? = nil
  var onSelectBookmark: (AudioBookmark) -> Void = { _ in }
  /// Queues one chapter in Up Next; nil where the playing title's chapters cannot be queued.
  var onQueueChapter: ((ChapterQueueAction, ListeningQueueChapter) -> Void)? = nil
  /// Appends Select mode's chapters to Up Next in the order chosen; nil offers no Select mode.
  var onQueueChapters: (([ListeningQueueChapter]) -> Void)? = nil
  let onSelect: (PlaybackChapter) -> Void

  @State private var section: Mode = .chapters
  /// Non-nil while Select mode is on.
  @State private var selection: ChapterSelection?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        // In the body, as the item page's Chapters | Contents switch is: a principal toolbar item
        // sits on the bar's glass and loses the control's own glass selection thumb.
        if bookmarksModel != nil {
          Picker("Show", selection: $section) {
            Text("Chapters").tag(Mode.chapters)
            Text("Bookmarks").tag(Mode.bookmarks)
          }
          .pickerStyle(.segmented)
          .padding(.horizontal, WhirrSpacing.medium)
          .padding(.vertical, WhirrSpacing.small)
        }

        content
          .frame(maxHeight: .infinity)
      }
      .navigationTitle(section == .bookmarks ? "Bookmarks" : "Chapters")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(role: .close) {
            dismiss()
          }
        }
        if offersSelectMode {
          ToolbarItem(placement: .topBarTrailing) {
            ChapterSelectModeButton(selection: $selection)
          }
        }
      }
      // Select mode belongs to the chapter list; another tab leaves it.
      .onChange(of: section) { selection = nil }
    }
  }

  private var offersSelectMode: Bool {
    onQueueChapters != nil && section == .chapters && chapters.isEmpty == false
  }

  @ViewBuilder
  private var content: some View {
    if let bookmarksModel, section == .bookmarks {
      PlayerBookmarksList(model: bookmarksModel, chapters: chapters) { bookmark in
        onSelectBookmark(bookmark)
        dismiss()
      }
    } else {
      ChapterSelectorList(
        chapters: chapters, currentChapterIndex: currentChapterIndex, isFinished: isFinished,
        readListPosition: readListPosition,
        onQueueAction: onQueueChapter.map { onQueueChapter in
          { row, action in
            onQueueChapter(action, ChapterQueueAction.queueChapter(row.chapter, displayTitle: row.title))
          }
        },
        selection: $selection,
        onQueueSelection: onQueueChapters.map { onQueueChapters in
          { rows in
            onQueueChapters(
              rows.map { ChapterQueueAction.queueChapter($0.chapter, displayTitle: $0.title) })
            selection = nil
          }
        }
      ) { chapter in
        onSelect(chapter)
        dismiss()
      }
    }
  }
}

/// The chapter list both chapter sheets show (the player's and the item-detail page's). It
/// supplies its own scrolling, so a host places it directly inside a `NavigationStack` and owns
/// only the title, close button, and dismissal order.
struct ChapterSelectorList: View {
  #if DEBUG
    @Environment(\.renderProbe) private var renderProbe
  #endif
  let chapters: [PlaybackChapter]
  /// The playing chapter's index; nil when this title is not playing. An index rather than the
  /// playhead, which republishes twice a second: a host passing the time rebuilds every row on
  /// each engine tick. Hosts derive it with `PlayheadDerivedValueReader`.
  let currentChapterIndex: Int?
  var isFinished = false
  /// The playhead at list cadence (`PlaybackModel.listPositionSeconds`) for the current row's
  /// progress. Only that row invokes it; the per-tick position would rebuild it on every tick.
  let readListPosition: () -> Double
  /// Up Next actions for a chapter row's context menu. Nil where the title's chapters cannot be
  /// queued.
  var onQueueAction: ((ChapterSelectorRow, ChapterQueueAction) -> Void)?
  /// Select mode, owned by the host's toolbar: non-nil while on. A row tap then chooses the
  /// chapter instead of seeking to it.
  var selection: Binding<ChapterSelection?> = .constant(nil)
  /// Queues the chosen rows in the order chosen.
  var onQueueSelection: (([ChapterSelectorRow]) -> Void)? = nil
  let onSelect: (PlaybackChapter) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Whether the list has been brought to the playing chapter. A host's index can arrive just
  /// after the list appears, so the first one is scrolled to then; later chapter changes are not.
  @State private var hasScrolledToCurrent = false

  private var rows: [ChapterSelectorRow] {
    ChapterSelectorPresentation.rows(
      chapters: chapters, currentIndex: currentChapterIndex, isFinished: isFinished)
  }

  var body: some View {
    #if DEBUG
      let _ = renderProbe?.count("ChapterSelectorList")
    #endif
    let rows = self.rows
    return ScrollViewReader { proxy in
      List {
        ForEach(rows) { row in
          chapterRow(row)
            .id(row.id)
        }
      }
      .listStyle(.plain)
      .overlay {
        if chapters.isEmpty {
          ContentUnavailableView(
            "No Chapters",
            systemImage: "list.bullet.rectangle",
            description: Text("This title does not include chapter markers.")
          )
        }
      }
      .onChange(of: currentChapterIndex, initial: true) { _, index in
        guard hasScrolledToCurrent == false, let index, chapters.indices.contains(index) else { return }
        hasScrolledToCurrent = true
        proxy.scrollTo(index, anchor: .center)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let chosen = selection.wrappedValue, let onQueueSelection {
          Button {
            onQueueSelection(chosen.rows(in: rows))
          } label: {
            Text(chosen.addLabel(in: rows))
              .frame(maxWidth: .infinity, minHeight: WhirrMetric.minimumTouchTarget)
          }
          // Stated, not inherited: the expanded player's own tint is near-white in dark appearance.
          .appPrimaryCapsule()
          .disabled(chosen.count == 0)
          .padding(.horizontal, WhirrSpacing.medium)
          .padding(.vertical, WhirrSpacing.small)
          // Fade scrolling rows into the sheet before they reach the glass capsule.
          .background {
            Rectangle()
              .fill(.background)
              .mask {
                VStack(spacing: 0) {
                  LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: WhirrSpacing.large)
                  Color.black
                }
              }
              .padding(.top, -WhirrSpacing.small)
              .ignoresSafeArea(edges: .bottom)
          }
          .accessibilityIdentifier(PlayerAccessibilityID.chapterQueueSelection)
          .transition(PlayerMotion.toastTransition(reduceMotion: reduceMotion))
        }
      }
      // Entering or leaving Select mode slides the bar in and lets the rows' indicators replace
      // in place, rather than both snapping.
      .animation(
        PlayerMotion.toastAnimation(reduceMotion: reduceMotion),
        value: selection.wrappedValue == nil)
    }
  }

  @ViewBuilder
  private func chapterRow(_ row: ChapterSelectorRow) -> some View {
    if let chosen = selection.wrappedValue {
      selectableRow(row, number: chosen.number(of: row.id))
    } else {
      playableRow(row)
    }
  }

  /// Select mode's row: a tap chooses it or lets it go, and its number says where it will queue.
  private func selectableRow(_ row: ChapterSelectorRow, number: Int?) -> some View {
    ChapterRow(
      title: row.displayTitle,
      partLabel: row.partLabel,
      readProgress: { row.progress(at: readListPosition()) },
      timingText: "\(row.startLabel) · \(row.durationLabel)",
      isCurrent: row.isCurrent,
      isCompleted: row.isCompleted,
      trailingIndicatorSystemImage: ChapterSelection.indicatorSymbol(number: number),
      accessibilityLabel: row.accessibilityLabel,
      accessibilityValue:
        "\(row.startLabel), \(row.spokenDurationLabel), "
        + ChapterSelection.accessibilityValue(number: number),
      onSelect: { selection.wrappedValue?.toggle(row.id) }
    )
    .accessibilityAddTraits(number == nil ? [] : .isSelected)
  }

  private func playableRow(_ row: ChapterSelectorRow) -> some View {
    ChapterRow(
      title: row.displayTitle,
      partLabel: row.partLabel,
      readProgress: { row.progress(at: readListPosition()) },
      timingText: "\(row.startLabel) · \(row.durationLabel)",
      isCurrent: row.isCurrent,
      isCompleted: row.isCompleted,
      trailingIndicatorSystemImage: row.isCurrent
        ? "waveform"
        : row.isCompleted ? "checkmark.circle.fill" : nil,
      accessibilityLabel: row.accessibilityLabel,
      accessibilityValue:
        "\(row.startLabel), \(row.spokenDurationLabel)"
        + (row.isCurrent ? ", currently playing" : row.isCompleted ? ", completed" : ""),
      onSelect: { onSelect(row.chapter) }
    )
    .contextMenu {
      if let onQueueAction {
        ForEach(ChapterQueueAction.allCases) { action in
          Button {
            onQueueAction(row, action)
          } label: {
            Label(action.label, systemImage: action.systemImage)
          }
        }
      }
    }
  }
}

/// The chapter sheets' toolbar switch into and out of Select mode.
struct ChapterSelectModeButton: View {
  @Binding var selection: ChapterSelection?

  var body: some View {
    Button(selection == nil ? ChapterSelection.selectLabel : ChapterSelection.cancelLabel) {
      selection = selection == nil ? ChapterSelection() : nil
    }
    .accessibilityHint(selection == nil ? ChapterSelection.selectHint : "")
    .accessibilityIdentifier(PlayerAccessibilityID.chapterSelectMode)
  }
}
