import AppModel
import SwiftUI

/// The reader's "Download Audiobook?" dialog: shown
/// while a reader action waits on an audiobook that is not on the phone. Cancel keeps the page
/// and playback as they are; nothing downloads until Download Audiobook is chosen.
struct ReaderAudioDialog: ViewModifier {
  let model: ReaderModel
  let isReading: Bool

  func body(content: Content) -> some View {
    content.alert(
      ReaderCopy.audioDialogTitle,
      // The buttons end the dialog themselves: confirming moves the status on, and dismissal
      // here would drop the action before the confirm could read it.
      isPresented: Binding(get: { isReading && model.pickUp == .needsAudio }, set: { _ in })
    ) {
      Button(ReaderCopy.audioDialogConfirm) { model.confirmAudioDownload() }
      Button(ReaderCopy.audioDialogCancel, role: .cancel) { model.dismissPickUp() }
    } message: {
      Text(model.audioDialogMessage ?? "")
    }
  }
}

extension View {
  func readerAudioDialog(model: ReaderModel, isReading: Bool) -> some View {
    modifier(ReaderAudioDialog(model: model, isReading: isReading))
  }
}
