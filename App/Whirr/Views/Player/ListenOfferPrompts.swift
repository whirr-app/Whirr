import AppModel
import DesignSystem
import SwiftUI

/// What the listen offer's buttons do. Item detail answers its own model; every other Play
/// answers through `ListenOfferStarts`.
struct ListenOfferPromptActions {
  var jump: () -> Void
  /// Plays as the tap would have without the offer.
  var resume: () -> Void
  var cancel: () -> Void
}

extension ListenOfferPromptActions {
  init(starts: ListenOfferStarts) {
    self.init(jump: starts.jump, resume: starts.resume, cancel: starts.cancel)
  }
}

/// The listen offer's dialog, its not-found message and its
/// already-past message.
struct ListenOfferPrompts: ViewModifier {
  let offer: ListenOfferModel?
  let actions: ListenOfferPromptActions

  func body(content: Content) -> some View {
    content
      .confirmationDialog(
        ReaderCopy.listenOfferTitle(gap: offer?.listenOfferGap),
        isPresented: Binding(
          get: { offer?.isOffering ?? false }, set: { offer?.isOffering = $0 }),
        titleVisibility: .visible
      ) {
        // The default action draws prominent: reading ahead is why the dialog is up.
        Button(ReaderCopy.listenOfferFromPage) { actions.jump() }
          .keyboardShortcut(.defaultAction)
        Button(ReaderCopy.listenOfferResume) { actions.resume() }
        Button("Cancel", role: .cancel) { actions.cancel() }
      }
      .alert(
        ReaderCopy.listenOfferNotFound,
        isPresented: Binding(
          get: { offer?.status == .notFound }, set: { if $0 == false { offer?.dismissStatus() } })
      ) {
        Button(ReaderCopy.listenOfferResume) {
          offer?.dismissStatus()
          actions.resume()
        }
        Button("Cancel", role: .cancel) { offer?.dismissStatus() }
      }
      // Jump found the page behind where the audio already is.
      .alert(
        ReaderCopy.listenOfferAlreadyPast,
        isPresented: Binding(
          get: { offer?.status == .alreadyPast },
          set: { if $0 == false { offer?.dismissStatus() } })
      ) {
        Button(ReaderCopy.listenOfferResume) { offer?.resumeListening() }
        Button("Cancel", role: .cancel) { offer?.dismissStatus() }
      }
  }
}

extension EnvironmentValues {
  /// The shell's listen offer for every Play outside item detail; nil where nothing asks (the
  /// harness, previews), so those Plays start as before. The mini and expanded players are
  /// hosted outside the shell's SwiftUI tree, so the shell sets this on each of them too.
  @Entry var listenOfferStarts: ListenOfferStarts? = nil
}

extension View {
  /// Shows `starts`' ask here while `isActive`: exactly one host binds at a time, the expanded
  /// player while it is presented and the shell otherwise.
  @MainActor func listenOfferStartPrompts(_ starts: ListenOfferStarts?, isActive: Bool) -> some View {
    modifier(
      ListenOfferPrompts(
        offer: isActive ? starts?.offer : nil,
        actions: starts.map(ListenOfferPromptActions.init(starts:))
          ?? ListenOfferPromptActions(jump: {}, resume: {}, cancel: {})))
  }
}

/// The expanded player's toast slot while Jump finds the page:
/// the finding note takes the slot, and `otherwise` (the sleep-timer restart banner)
/// has it back after.
struct ListenOfferFindingBanner<Otherwise: View>: View {
  let starts: ListenOfferStarts?
  let otherwise: Otherwise

  init(starts: ListenOfferStarts?, @ViewBuilder otherwise: () -> Otherwise) {
    self.starts = starts
    self.otherwise = otherwise()
  }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let isFinding = ListenOfferFindingPresentation.isFinding(starts, itemID: nil)
    ZStack {
      if isFinding {
        PlayerToastBanner(systemImage: "text.book.closed", message: ReaderCopy.listenOfferFinding)
          .transition(PlayerMotion.toastTransition(reduceMotion: reduceMotion))
      } else {
        otherwise
      }
    }
    .animation(PlayerMotion.toastAnimation(reduceMotion: reduceMotion), value: isFinding)
    .allowsHitTesting(false)
  }
}

/// Whether Jump is finding the page, for `itemID` when one is given.
enum ListenOfferFindingPresentation {
  static func isFinding(_ starts: ListenOfferStarts?, itemID: String?) -> Bool {
    guard let offer = starts?.offer, offer.status == .finding else { return false }
    return itemID.map { $0 == offer.itemID } ?? true
  }
}
