import Observation
import Persistence

/// The form always presents the last persisted pair. A draft edits only one edge so an
/// incoming iCloud update to the other edge while the editor is open survives Save.
@MainActor
@Observable
public final class ShowPodcastCutsModel {
  public enum Edge: String, Identifiable, Sendable {
    case intro = "Skip intro"
    case outro = "Skip outro"
    public var id: String { rawValue }

    public func seconds(in pair: PodcastCutSettings) -> Int {
      self == .intro ? pair.intro : pair.outro
    }
  }

  public private(set) var saved: PodcastCutSettings?
  public private(set) var saving = false
  public var failed = false

  private var observedItemID: String?

  public init() {}

  public func observe(_ updates: AsyncStream<PodcastCutSettings>, itemID: String) async {
    // Keep the current selection visible when observation moves between the two screens.
    if observedItemID != itemID {
      saved = nil
      observedItemID = itemID
    }
    for await pair in updates {
      guard !Task.isCancelled else { return }
      saved = pair
    }
  }

  public func save(edge: Edge, seconds: Int, itemID: String, store: any PodcastCutWriting) async {
    guard let saved, !saving, PodcastCutSettings.range.contains(seconds) else { return }
    let pair = PodcastCutSettings(
      intro: edge == .intro ? seconds : saved.intro,
      outro: edge == .outro ? seconds : saved.outro)
    guard pair != saved else { return }
    saving = true
    defer { saving = false }
    do {
      try await store.save(pair, itemID: itemID)
      // A second tap can precede the observation of this write. Keep newer observations intact.
      if self.saved == saved && observedItemID == itemID { self.saved = pair }
    } catch {
      failed = true
    }
  }
}
