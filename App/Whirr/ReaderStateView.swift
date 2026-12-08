import AppModel
import DesignSystem
import SwiftUI

/// What the reader's cover shows before, or instead of, the book. Pure so every state's icon,
/// title, and action is pinned without a host.
enum ReaderStatePresentation: Equatable {
  enum Action: Equatable {
    case resumeDownload
    case retryDownload

    var title: String {
      switch self {
      case .resumeDownload: ReaderCopy.resumeDownload
      case .retryDownload: "Download Again"
      }
    }
  }

  case none
  /// `fraction` nil is indeterminate.
  case progress(label: String, fraction: Double?)
  case message(systemImage: String, title: String, message: String, action: Action?)

  static func resolve(
    state: ReaderModel.State, errorMessage: String?, isOpeningIndicatorVisible: Bool,
    canResumeDownload: Bool, canRetryDownload: Bool
  ) -> Self {
    let retry: Action? = canRetryDownload ? .retryDownload : nil
    switch state {
    case .idle, .opening:
      // The opaque cover behind this view is immediate; the spinner waits for the model's
      // reveal threshold so a fast local open never flashes it.
      return isOpeningIndicatorVisible ? .progress(label: "Opening book…", fraction: nil) : .none
    case .downloading(let progress):
      return .progress(label: "Downloading book…", fraction: progress)
    // A held transfer gets the reason instead of a bar. The bar was the whole problem: on
    // cellular a Wi-Fi hold never moves, so it read as the app being stuck.
    case .downloadHeld:
      return .message(
        systemImage: "pause.circle", title: "Download Paused",
        message: errorMessage ?? ReaderCopy.downloadFailed,
        action: canResumeDownload ? .resumeDownload : nil)
    case .unavailable:
      // Still asking the server which file is the book: that is waiting, not a dead end.
      if errorMessage == ReaderCopy.ebookIdentityNotFetched {
        return .progress(label: ReaderCopy.ebookIdentityNotFetched, fraction: nil)
      }
      return .message(
        systemImage: "book.closed", title: "No Book to Read",
        message: errorMessage ?? ReaderCopy.noEpub, action: nil)
    case .drmProtected:
      return .message(
        systemImage: "lock", title: "Protected Book",
        message: errorMessage ?? "The book cannot be opened.", action: retry)
    case .recoverableError, .unopenable, .publicationServerFailure:
      return .message(
        systemImage: "exclamationmark.triangle", title: "Couldn't Open Book",
        message: errorMessage ?? "The book cannot be opened.", action: retry)
    case .reading:
      return .none
    }
  }

  var title: String? {
    if case .message(_, let title, _, _) = self { return title }
    return nil
  }

  var messageText: String? {
    if case .message(_, _, let message, _) = self { return message }
    return nil
  }

  var action: Action? {
    if case .message(_, _, _, let action) = self { return action }
    return nil
  }

  /// Which layout is drawn, so a change of layout (or from one message to another) crossfades
  /// while a moving download bar does not re-run the transition on every tick.
  var layoutKey: String {
    switch self {
    case .none: "none"
    case .progress(let label, let fraction): "progress:\(fraction == nil):\(label)"
    case .message(let systemImage, let title, _, _): "message:\(systemImage):\(title)"
    }
  }
}

struct ReaderStateView: View {
  let model: ReaderModel
  let theme: DesignSystem.ReaderTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var presentation: ReaderStatePresentation {
    ReaderStatePresentation.resolve(
      state: model.state, errorMessage: model.errorMessage,
      isOpeningIndicatorVisible: model.isOpeningIndicatorVisible,
      canResumeDownload: model.canResumeDownload, canRetryDownload: model.canRetryDownload)
  }

  var body: some View {
    let presentation = presentation
    ZStack {
      content(presentation)
        .id(presentation.layoutKey)
        .transition(.opacity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .animation(ReaderChromeMotion.animation(reduceMotion: reduceMotion), value: presentation.layoutKey)
    .foregroundStyle(theme.palette.foregroundColor)
    // Spinners and the retry button would otherwise use the system accent, which reads as a
    // different app's blue on the sepia and dark pages.
    .tint(theme.palette.accentColor)
    .accessibilityIdentifier(ReaderAccessibilityID.page)
  }

  @ViewBuilder
  private func content(_ presentation: ReaderStatePresentation) -> some View {
    switch presentation {
    case .none:
      Color.clear
    case .progress(let label, let fraction):
      Group {
        if let fraction {
          ProgressView(value: fraction) { Text(label) }
            .frame(maxWidth: 260)
        } else {
          ProgressView { Text(label).multilineTextAlignment(.center) }
        }
      }
      .padding(WhirrSpacing.large)
    case .message(let systemImage, let title, let message, let action):
      ContentUnavailableView {
        Label(title, systemImage: systemImage)
      } description: {
        Text(message)
      } actions: {
        if let action {
          Button(action.title) { perform(action) }
            // States its tint and label ink together, so it reads on every reader theme.
            .appPrimaryCapsule()
        }
      }
    }
  }

  private func perform(_ action: ReaderStatePresentation.Action) {
    switch action {
    case .resumeDownload: Task { await model.resumeDownload() }
    case .retryDownload: Task { await model.retryDownload() }
    }
  }
}
