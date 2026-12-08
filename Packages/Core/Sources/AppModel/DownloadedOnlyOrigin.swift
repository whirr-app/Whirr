/// Who turned the Library's Downloaded filter on. The offline prompt's filter is undone when the
/// device is back online; the reader's never is. `nil` whenever Downloaded is off.
public enum DownloadedOnlyOrigin: Sendable, Equatable {
  case reader
  case offlinePrompt
}
