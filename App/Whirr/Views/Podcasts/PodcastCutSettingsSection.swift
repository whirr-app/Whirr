import AppModel
import Persistence
import SwiftUI

/// The stored pair stays visible until the write succeeds. Cancelling discards only the draft.
struct PodcastCutSettingsSection: View {
  let itemID: String
  let store: PodcastCutStore

  private typealias Edge = ShowPodcastCutsModel.Edge
  @State private var model = ShowPodcastCutsModel()

  var body: some View {
    Section {
      row(.intro)
        .task(id: itemID) { await model.observe(store.observe(itemID: itemID), itemID: itemID) }
      row(.outro)
    } footer: {
      Text(footer)
    }
  }

  private var footer: String {
    let copy =
      "Applies when you next open an episode. Rewind or scrub to hear skipped sections. "
      + "Short episodes and episodes with an uncertain length play in full."
    if case .abs = PodcastSourceIdentity(itemId: itemID)?.source {
      return copy + " These settings apply only to this account on this device."
    }
    return copy
  }

  private func row(_ edge: Edge) -> some View {
    NavigationLink {
      PodcastCutsSettingsView(itemID: itemID, store: store, model: model)
    } label: {
      LabeledContent(edge.rawValue, value: model.saved.map { Self.label(edge.seconds(in: $0)) } ?? "…")
    }
    .disabled(model.saved == nil)
  }

  static func label(_ seconds: Int) -> String {
    guard seconds > 0 else { return "Off" }
    return Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
  }
}
