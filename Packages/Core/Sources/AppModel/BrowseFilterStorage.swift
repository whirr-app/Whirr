import Foundation
import Persistence

/// Persistence for the Library's and Search's filters. Kept on the device for the signed-in account,
/// and cleared at logout: one string each in `UserDefaults`, with the unfiltered default stored as no
/// key. Nothing reaches the database.
///
/// Pure string transforms with a thin `UserDefaults` surface, so the encoding is testable without
/// a defaults suite. Every decode path degrades to an unfiltered library: the filter outlives the
/// launch that set it, so a string from a future version, or a corrupt one, must not crash or
/// leave an invisible filter.
/// The two operations this storage needs from a preferences store, so tests can inject an in-memory
/// double: `UserDefaults(suiteName:)` writes a real plist and registers with `cfprefsd`. It does
/// not own the key; `BrowseFilterStorage` is the only place that knows it.
public protocol BrowseFilterDefaults: AnyObject {
  func filterString(forKey key: String) -> String?
  /// `nil` removes the key, so the unfiltered case stores nothing at all.
  func setFilterString(_ value: String?, forKey key: String)
}

extension UserDefaults: BrowseFilterDefaults {
  public func filterString(forKey key: String) -> String? { string(forKey: key) }

  public func setFilterString(_ value: String?, forKey key: String) {
    if let value {
      set(value, forKey: key)
    } else {
      removeObject(forKey: key)
    }
  }
}

public enum BrowseFilterStorage {
  /// Which screen's filter a load/save is for. Library and Search share one control over
  /// `BrowseFilters` but keep separate values, so a narrowed Library does not narrow the next
  /// search. `library`'s key must not change: renaming it would unfilter existing installs.
  public enum Screen: Sendable, CaseIterable {
    case library
    case search

    public var storageKey: String {
      switch self {
      case .library: return "library.filters"
      case .search: return "search.filters"
      }
    }
  }

  /// Removes every screen's stored filter, so the next account starts unfiltered.
  public static func clearAll(from defaults: any BrowseFilterDefaults) {
    for screen in Screen.allCases {
      defaults.setFilterString(nil, forKey: screen.storageKey)
    }
  }

  private static let fieldSeparator: Character = ";"
  private static let listSeparator: Character = ","
  private static let categoriesField = "categories"
  private static let downloadedField = "downloaded"
  private static let playbackField = "playback"
  private static let downloadedByReader = "1"
  /// An older build reads any value but `1` as off, which shows the library unfiltered: the safe
  /// direction for a filter it cannot undo.
  private static let downloadedByOfflinePrompt = "offline"

  /// Emits only the engaged dimensions, in a fixed field order, with categories in
  /// `ItemMediaCategory.allCases` order, so the stored value depends on the filter alone and never
  /// on the order the reader flipped the controls in.
  public static func stored(filters: BrowseFilters) -> String {
    stored(filters: filters, origin: nil)
  }

  private static func stored(filters: BrowseFilters, origin: DownloadedOnlyOrigin?) -> String {
    var fields: [String] = []
    if let categories = filters.categories {
      let names = ItemMediaCategory.allCases.filter(categories.contains).map(\.rawValue)
      if names.isEmpty == false {
        fields.append("\(categoriesField)=\(names.joined(separator: String(listSeparator)))")
      }
    }
    if filters.downloadedOnly {
      let value = origin == .offlinePrompt ? downloadedByOfflinePrompt : downloadedByReader
      fields.append("\(downloadedField)=\(value)")
    }
    if filters.playback != .any {
      fields.append("\(playbackField)=\(filters.playback.rawValue)")
    }
    return fields.joined(separator: String(fieldSeparator))
  }

  public static func filters(in stored: String) -> BrowseFilters {
    decode(stored).filters
  }

  private static func decode(_ stored: String) -> (filters: BrowseFilters, origin: DownloadedOnlyOrigin?) {
    var categories: Set<ItemMediaCategory> = []
    var origin: DownloadedOnlyOrigin?
    var playback = PlaybackFilter.any

    for field in stored.split(separator: fieldSeparator) {
      let parts = field.split(separator: "=", maxSplits: 1).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard parts.count == 2 else { continue }
      switch parts[0] {
      case categoriesField:
        // Unknown names are dropped rather than failing the whole field. A category this version
        // does not know about must not take the reader's other dimensions down with it.
        categories.formUnion(
          parts[1]
            .split(separator: listSeparator)
            .compactMap { ItemMediaCategory(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
      case downloadedField:
        switch parts[1] {
        case downloadedByReader: origin = .reader
        case downloadedByOfflinePrompt: origin = .offlinePrompt
        default: origin = nil
        }
      case playbackField:
        playback = PlaybackFilter(rawValue: parts[1]) ?? .any
      default:
        continue
      }
    }

    let filters = BrowseFilters(
      categories: categories, downloadedOnly: origin != nil, playback: playback)
    return (filters, origin)
  }

  public static func load(
    _ screen: Screen, from defaults: any BrowseFilterDefaults
  ) -> BrowseFilters {
    filters(in: defaults.filterString(forKey: screen.storageKey) ?? "")
  }

  /// Stores nothing for the unfiltered case, so a fresh install and a cleared filter are the same
  /// state on disk.
  public static func save(
    _ filters: BrowseFilters, for screen: Screen, to defaults: any BrowseFilterDefaults
  ) {
    let encoded = stored(filters: filters)
    defaults.setFilterString(encoded.isEmpty ? nil : encoded, forKey: screen.storageKey)
  }

  // MARK: - The Library's Downloaded origin

  /// The Library's filter with who turned Downloaded on. Search has no offline prompt and keeps
  /// `load`/`save`, which read the same string.
  public static func loadLibrary(
    from defaults: any BrowseFilterDefaults
  ) -> (filters: BrowseFilters, origin: DownloadedOnlyOrigin?) {
    decode(defaults.filterString(forKey: Screen.library.storageKey) ?? "")
  }

  /// An origin is stored only while Downloaded is on.
  public static func saveLibrary(
    _ filters: BrowseFilters, origin: DownloadedOnlyOrigin?, to defaults: any BrowseFilterDefaults
  ) {
    let encoded = stored(filters: filters, origin: filters.downloadedOnly ? origin : nil)
    defaults.setFilterString(encoded.isEmpty ? nil : encoded, forKey: Screen.library.storageKey)
  }
}
