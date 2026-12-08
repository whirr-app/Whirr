import Observation
import SyncEngine

/// The Library's offer to show downloaded items only while the device has no network path, and the
/// undo of that filter when it is back online.
///
/// Only `.unreachable(.noNetworkPath)` counts as offline. It comes straight from the system's path
/// monitor; `.serverUnreachable` is a belief inferred from failed requests that can stay latched
/// for minutes after the server is back, so it neither offers the prompt nor keeps its filter.
///
/// An outage is a run of `.noNetworkPath` states; a dismissal lasts for that run. Once any evidence
/// has arrived, every other state undoes a Downloaded filter the prompt turned on, including the
/// `.unknown` the monitor publishes when the path returns. The cold-launch `.unknown` that precedes
/// any evidence does not, so a relaunch with no network keeps the stored filter.
///
/// Lives as long as its graph: `RootModel` builds it, attaches the browse model when that exists,
/// and the composition binds it to the graph's `ConnectivityModel`.
@MainActor
@Observable
public final class OfflineDownloadedPromptModel {
  /// The open outage, counted up by this model. `nil` while not offline.
  private(set) var outageID: UInt64?
  private var dismissedOutageID: UInt64?
  private var browseModel: LibraryBrowseModel?

  @ObservationIgnored private var nextOutageID: UInt64 = 0
  @ObservationIgnored private var hasEvidence = false
  @ObservationIgnored private var bindingGeneration = 0
  /// A dismissal adopted from the graph this one replaced, waiting for this model's first outage.
  @ObservationIgnored private var carriesDismissal = false

  public init() {}

  /// Whether the model offers the prompt: offline, not dismissed for this outage, and Downloaded
  /// not already on. The screen adds its own conditions through `OfflineDownloadedPromptPolicy`.
  public var isOffered: Bool {
    guard let outageID, outageID != dismissedOutageID, let browseModel else { return false }
    return browseModel.filters.downloadedOnly == false
  }

  /// Whether the reader dismissed the outage now open.
  public var isDismissedForOpenOutage: Bool {
    outageID != nil && outageID == dismissedOutageID
  }

  /// Hands over the browse model once `RootModel` has built it, applying the revert to whatever
  /// state has already been observed.
  public func attach(_ browseModel: LibraryBrowseModel) {
    self.browseModel = browseModel
    revertIfOnline()
  }

  public func observe(_ reachability: ServerReachability) {
    if reachability != .unknown { hasEvidence = true }
    if case .unreachable(.noNetworkPath, since: _) = reachability {
      if outageID == nil {
        nextOutageID &+= 1
        outageID = nextOutageID
        if carriesDismissal { dismissedOutageID = outageID }
      }
      carriesDismissal = false
    } else {
      if outageID != nil { outageID = nil }
      if hasEvidence { carriesDismissal = false }
    }
    revertIfOnline()
  }

  public func showDownloaded() {
    browseModel?.applyOfflineDownloadedOnly()
  }

  /// Hides the prompt until the next outage.
  public func dismiss() {
    dismissedOutageID = outageID
  }

  /// Keeps a dismissal across a same-account rebuild, so an address switch partway through an
  /// outage does not bring back a prompt the reader just closed. Only a dismissal of `outgoing`'s
  /// open outage carries, and only until this model first sees the device online.
  public func adoptDismissal(from outgoing: OfflineDownloadedPromptModel) {
    guard outgoing.isDismissedForOpenOutage else { return }
    if let outageID {
      dismissedOutageID = outageID
    } else if hasEvidence == false {
      carriesDismissal = true
    }
  }

  /// Follows `connectivity` for the life of this model, delivering its current state first. A
  /// `nil` model (a graph with no account) binds nothing.
  public func bind(to connectivity: ConnectivityModel?) {
    bindingGeneration &+= 1
    guard let connectivity else { return }
    follow(connectivity, generation: bindingGeneration)
  }

  private func follow(_ connectivity: ConnectivityModel, generation: Int) {
    let reachability = withObservationTracking {
      connectivity.reachability
    } onChange: { [weak self, weak connectivity] in
      // `onChange` fires before the new value is stored, so the re-arming read waits a turn.
      Task { @MainActor [weak self, weak connectivity] in
        guard let self, let connectivity, self.bindingGeneration == generation else { return }
        self.follow(connectivity, generation: generation)
      }
    }
    observe(reachability)
  }

  private func revertIfOnline() {
    guard hasEvidence, outageID == nil else { return }
    browseModel?.revertOfflineDownloadedOnly()
  }
}
