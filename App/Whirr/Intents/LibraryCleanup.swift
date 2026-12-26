import Foundation
import os

/// This record outlives account deletion. A missing or unreadable record never licenses
/// reuse of existing system data, including after a crash or restore.
@available(iOS 27.0, *)
@MainActor
final class LibraryCleanup {
  private struct State: Codable {
    var owner: String?
    var pending = true
    var donated: Set<String> = []
  }
  private let file: URL
  private var state: State
  var donated: Set<String> { state.donated }

  init(directory: URL = URL.applicationSupportDirectory) {
    file = directory.appending(path: "LibraryDiscovery/publication.json")
    state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: file))) ?? State()
  }

  func requiresWipe(for owner: String?) -> Bool {
    state.pending || state.owner != owner
  }

  func mark() {
    state.pending = true
    do { try persist() } catch {
      // A missing stamp also requires a wipe. Invalidate an old, apparently clean stamp
      // even when there was no space to replace it atomically.
      try? FileManager.default.removeItem(at: file)
      LibraryDiscovery.log.error("Could not save the library cleanup marker.")
    }
  }

  private func persist() throws {
    let folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var url = folder
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try url.setResourceValues(values)
    try JSONEncoder().encode(state).write(
      to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  func record(_ ids: Set<String>) throws {
    state.donated = ids
    try persist()
  }

  func wipe(
    for owner: String?, index: () async throws -> Void, donations: () async throws -> Void,
    suggestions: () async throws -> Void
  ) async throws {
    mark()
    var failed = false
    do { try await index() } catch { failed = true }
    do { try await donations() } catch { failed = true }
    do { try await suggestions() } catch { failed = true }
    guard !failed else { throw LibraryFailure.unavailable }
    try Task.checkCancellation()
    state = State(owner: owner, pending: false)
    do { try persist() } catch {
      state.pending = true
      throw error
    }
  }
}
