import Foundation

/// The podcasts-only mode's first-entry sheet: the four ways to fill an empty Home. It is the
/// introduction's replacement in the mode, so it reuses that sheet's no-server lede and marks it
/// seen; its own marker is device-local and versioned like the introduction's.
public enum BringYourShowsPresentation {
  /// Bump when the copy or rows change enough that existing listeners should see it again.
  public static let currentVersion = 1

  public static let title = "Bring Your Shows"
  /// The introduction's no-server lede, verbatim: in this mode there is no server library to
  /// mention.
  public static let lede = PodcastIntroductionCopy.deviceLede
  public static let notNow = "Skip for Now"

  /// One tappable way to fill Home. `Skip for Now` is the sheet's pinned dismissal rather than a row.
  public enum Row: String, CaseIterable, Sendable {
    case addPodcast
    case importOPML
    case restoreBackup
    case turnOnICloudSync

    public var title: String {
      switch self {
      case .importOPML: "Import an OPML File"
      case .addPodcast: AddFeedSheetPresentation.idleTitle
      case .restoreBackup: "Restore a Whirr Backup"
      case .turnOnICloudSync: "Turn On iCloud Sync"
      }
    }

    public var detail: String {
      switch self {
      case .importOPML: "Import your subscriptions from another podcast app."
      case .addPodcast: "Search by name or paste a feed link."
      case .restoreBackup: "Restore shows and listening progress from a file."
      case .turnOnICloudSync: "Sync shows and listening progress across your devices."
      }
    }

    /// Apple Podcasts has no subscription export, so the OPML row says so rather than leaving the
    /// listener hunting for a file that cannot exist.
    public var footnote: String? {
      self == .importOPML ? "Apple Podcasts can’t export OPML files." : nil
    }

    public var systemImage: String {
      switch self {
      case .importOPML: "square.and.arrow.down"
      case .addPodcast: "magnifyingglass"
      case .restoreBackup: "arrow.counterclockwise"
      case .turnOnICloudSync: "icloud"
      }
    }
  }

  /// Whether the sheet is due on first entry: in the mode, following nothing, and not yet seen on
  /// this device. A connected shell never shows it.
  public static func shouldPresent(
    isPodcastsOnly: Bool, followedShowCount: Int, seenVersion: Int?
  ) -> Bool {
    guard isPodcastsOnly, followedShowCount == 0 else { return false }
    return (seenVersion ?? 0) < currentVersion
  }

  /// The rows in order. Turning iCloud sync on makes its row ask for something already on, so the
  /// row leaves the sheet; the other three stay.
  public static func rows(iCloudSyncEnabled: Bool) -> [Row] {
    Row.allCases.filter { $0 != .turnOnICloudSync || iCloudSyncEnabled == false }
  }

  /// What Home's empty state opens. In the mode it reopens this sheet, the only onboarding surface;
  /// the connected app keeps its Add Podcast action.
  public enum HomeEmptyStateAction: Sendable, Equatable {
    case addPodcast
    case bringYourShows
  }

  public static func homeEmptyStateAction(isPodcastsOnly: Bool) -> HomeEmptyStateAction {
    isPodcastsOnly ? .bringYourShows : .addPodcast
  }
}

public protocol BringYourShowsMarking: Sendable {
  func seenVersion() -> Int?
  func markSeen()
}

/// Ordinary device-local marker. It may migrate with a device backup: re-showing the sheet after a
/// restore is harmless, unlike consent, so no install identity is involved. Keep the key out of
/// `ICloudSettingsSync.syncedKeys`.
public final class BringYourShowsPreference: BringYourShowsMarking, @unchecked Sendable {
  public static let storageKey = "podcasts.bringYourShows.seenVersion"

  private let lock = NSLock()
  private let defaults: UserDefaults

  public init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  public func seenVersion() -> Int? {
    lock.lock()
    defer { lock.unlock() }
    return defaults.object(forKey: Self.storageKey) as? Int
  }

  public func markSeen() {
    lock.lock()
    defer { lock.unlock() }
    defaults.set(BringYourShowsPresentation.currentVersion, forKey: Self.storageKey)
  }
}
