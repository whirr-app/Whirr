import AppIntents
import AppModel
import Foundation
import Persistence

@available(iOS 27.0, *)
extension LibraryDiscovery {
  private func read(_ query: (LibraryEntityResolver) async throws -> [SpotlightLibraryEntry]) async throws
    -> [SpotlightLibraryEntry]
  {
    guard SiriPlaybackIntentRuntime.router.isBound, let graph else { return [] }
    let token = epoch
    if !admitted { _ = await preparation?.result }
    guard admitted, token == epoch else { return [] }
    let result: [SpotlightLibraryEntry]
    do { result = try await query(graph.resolver) } catch { throw LibraryFailure.unavailable }
    guard token == epoch, admitted else { return [] }
    return result
  }

  func rows(ids: [String]) async throws -> [SpotlightLibraryEntry] {
    let interval = CleanRoomPerformanceSignposts.beginInterval("LibraryOpen.read", note: "ids")
    defer { CleanRoomPerformanceSignposts.endInterval("LibraryOpen.read", state: interval) }
    return try await read { try await $0.resolve(ids) }
  }

  func matches(_ kind: SpotlightLibraryEntry.Kind, _ text: String) async throws -> [SpotlightLibraryEntry] {
    guard LibraryOpenMailbox.acceptsSearch(text) else { return [] }
    return try await read { try await $0.reader.matching(accountID: $0.accountID, kind: kind, query: text) }
  }

  func suggestions(_ kind: SpotlightLibraryEntry.Kind) async throws -> [SpotlightLibraryEntry] {
    try await read { try await $0.suggestions(kind: kind) }
  }

  /// Resolved again when the system draws the row, so a withdrawn title yields no cover.
  func cover(id: String) async throws -> Data? {
    guard let row = try await rows(ids: [id]).first else { return nil }
    return await writer.thumbnail(row)
  }

  /// Nonisolated so the interval starts in the system's callback, not after the hop to the main actor.
  nonisolated func open(_ id: String) async throws {
    let interval = CleanRoomPerformanceSignposts.beginInterval("LibraryOpen.resolve", note: "intent")
    defer { CleanRoomPerformanceSignposts.endInterval("LibraryOpen.resolve", state: interval) }
    try await deliver(id)
  }

  func openSpotlight(identifier: String) {
    let interval = CleanRoomPerformanceSignposts.beginInterval("LibraryOpen.resolve", note: "activity")
    Task {
      defer { CleanRoomPerformanceSignposts.endInterval("LibraryOpen.resolve", state: interval) }
      try? await deliver(identifier)
    }
  }

  private func deliver(_ id: String) async throws {
    guard SiriPlaybackIntentRuntime.router.isBound else { throw LibraryFailure.unavailable }
    let ticket = LibraryOpenMailbox.shared.takeTicket()
    let token = epoch
    guard let row = try await rows(ids: [id]).first, token == epoch, admitted else { throw LibraryFailure.unavailable }
    guard let bare = LibraryOpenRequest(row), let seeds = graph?.seeds else { throw LibraryFailure.unavailable }
    let request = await seeds.fill(bare)
    guard token == epoch, admitted else { throw LibraryFailure.unavailable }
    LibraryOpenMailbox.shared.post(request, for: ticket)
  }

  func search(_ text: String) async throws {
    guard SiriPlaybackIntentRuntime.router.isBound, LibraryOpenMailbox.acceptsSearch(text)
    else { throw LibraryFailure.unavailable }
    let ticket = LibraryOpenMailbox.shared.takeTicket()
    let token = epoch
    if !admitted { _ = await preparation?.result }
    guard token == epoch, admitted else { throw LibraryFailure.unavailable }
    LibraryOpenMailbox.shared.post(.search(text), for: ticket)
  }
}
