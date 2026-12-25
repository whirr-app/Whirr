import Foundation
import WatchPlayback
import WatchProtocol

/// The received copies and their journal belong to the Watch install, not to an Audiobookshelf
/// account (ADR 0022): they open once launch's restore has settled, whatever it found, and stay
/// open across sign-in and sign-out.
extension WatchEpisodeSync {
  struct DeviceStores {
    let store: WatchReceivedEpisodeStore
    let journal: WatchNativeProgressJournal
  }

  /// The Watch install's stamp, once the device stores are open: what a bookmark and a playing
  /// report carry with no account signed in.
  var deviceStamp: WatchAccountStamp? { deviceStores?.store.accountStamp }

  var deviceRoot: URL {
    applicationSupport.appendingPathComponent("WatchDevice", isDirectory: true)
      .appendingPathComponent("ReceivedEpisodes", isDirectory: true)
  }

  /// Where each account's stores live, and where received copies lived before ADR 0022.
  var accountsRoot: URL { applicationSupport.appendingPathComponent("WatchAccounts", isDirectory: true) }

  /// The device stores, opened on first use after the restore settles. `nil` while it is still
  /// running, so the Audiobookshelf half of the ledger is known before received copies claim the
  /// rest, and `nil` when the storage cannot open (a write failure), which leaves the feature out
  /// until a later call opens it.
  @discardableResult
  func ensureDeviceStores() async -> DeviceStores? {
    if let deviceStores { return deviceStores }
    guard accountState != .unknown else { return nil }
    if let opening = deviceStoresOpening {
      await opening.value
      return deviceStores
    }
    let opening = Task { [weak self] in _ = await self?.openDeviceStores() }
    deviceStoresOpening = opening
    await opening.value
    deviceStoresOpening = nil
    return deviceStores
  }

  /// Hands over stores already opened. The host regressions drive playback through this, as
  /// `WatchSessionController.adopt` hands over a session graph.
  func adoptDeviceStores(store: WatchReceivedEpisodeStore, journal: WatchNativeProgressJournal) {
    deviceStores = DeviceStores(store: store, journal: journal)
  }

  private func openDeviceStores() async {
    guard let installID = await currentInstallID(),
      let stamp = try? WatchAccountStamp.device(installID: installID)
    else { return }
    if context?.downloadStore == nil { await recordUnopenedAudiobookshelfBytes() }
    do {
      let store = try WatchReceivedEpisodeStore(
        rootURL: deviceRoot, accountStamp: stamp, installID: installID, budget: storageBudget)
      let journal = try WatchNativeProgressJournal(
        fileURL: deviceRoot.appendingPathComponent("native-progress.json"), accountStamp: stamp)
      let imported = await moveLegacyCopies(into: journal)
      deviceStores = DeviceStores(store: store, journal: journal)
      WatchRSSDiagnostics.log("episodes_device_stores", ["outcome": "opened"])
      model?.session.restoreDeviceBookmark(stamp)
      // The imported rows' copies are not in the new store, so the next applied offer's retain
      // would drop an unreported partial listen. Report them first.
      if imported > 0 { await reportNativeProgress(excludingOpenRows: []) }
    } catch {
      WatchRSSDiagnostics.log("episodes_device_stores", ["outcome": "unavailable"])
      Self.note("received_episodes_unavailable")
    }
  }

  /// With no account signed in, no download store has told the ledger what Audiobookshelf files
  /// still sit on disk (a sign-in whose Keychain pair is gone keeps them), so they are measured.
  /// The next sign-in's download store replaces the figure with its own. The walk runs off the
  /// main actor; a store that opened meanwhile has already recorded its own figure.
  private func recordUnopenedAudiobookshelfBytes() async {
    let root = accountsRoot
    let bytes = await Task.detached(priority: .utility) {
      let accounts =
        (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
      return accounts.reduce(Int64(0)) { total, account in
        total + Self.fileBytes(under: account.appendingPathComponent("Downloads", isDirectory: true))
      }
    }.value
    guard context?.downloadStore == nil else { return }
    storageBudget.record(bytes, for: .audiobookshelf)
  }

  /// Copies an account fenced before ADR 0022: their listens move to the device journal, and the
  /// folder goes. The audio does not move, because the old store's paths hash the account stamp;
  /// the phone re-offers its desired set to the empty store. A journal that cannot take the rows
  /// leaves that folder for the next launch. Returns how many rows came across.
  private func moveLegacyCopies(into journal: WatchNativeProgressJournal) async -> Int {
    var imported = 0
    let manager = FileManager.default
    let accounts = (try? manager.contentsOfDirectory(at: accountsRoot, includingPropertiesForKeys: nil)) ?? []
    for account in accounts {
      let legacy = account.appendingPathComponent("ReceivedEpisodes", isDirectory: true)
      guard manager.fileExists(atPath: legacy.path) else { continue }
      do {
        let moved = try await journal.importLegacyRows(
          from: legacy.appendingPathComponent("native-progress.json"))
        WatchRSSDiagnostics.log("legacy_copies_moved", ["rows": String(moved)])
        imported += moved
      } catch {
        Self.note("legacy_copies_move_failed")
        continue
      }
      try? manager.removeItem(at: legacy)
    }
    return imported
  }

  nonisolated static func fileBytes(under root: URL) -> Int64 {
    let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
    guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else {
      return 0
    }
    var total: Int64 = 0
    for case let url as URL in files {
      guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
      total += Int64(values.fileSize ?? 0)
    }
    return total
  }
}
