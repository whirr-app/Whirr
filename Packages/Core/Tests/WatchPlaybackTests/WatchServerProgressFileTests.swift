import ABSApi
import Foundation
import Testing
import WatchProtocol

@testable import WatchPlayback

/// The server's places outlive a launch, for the account that wrote them.
@Suite struct WatchServerProgressFileTests {
  private func row(
    _ itemID: String, episodeID: String? = nil, position: Double?, at: TimeInterval?, finished: Bool = false
  ) -> MediaProgress {
    MediaProgress(
      libraryItemID: itemID, episodeID: episodeID, mediaItemID: nil, mediaItemType: nil,
      duration: 600, progress: nil, currentTime: position, isFinished: finished,
      hideFromContinueListening: false, ebookLocation: nil, ebookProgress: nil,
      lastUpdate: at.map { Date(timeIntervalSince1970: $0) }, startedAt: nil, finishedAt: nil)
  }

  @Test func savedPlacesLoadForTheirAccountOnly() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("ServerProgress", isDirectory: true)
    let file = WatchServerProgressFile(directory: directory, accountStamp: try accountStamp(account: "a", server: "s"))
    #expect(file.load().isEmpty)

    let book = row("book", position: 300, at: 9_000)
    let episode = row("show", episodeID: "episode", position: 600, at: 8_000, finished: true)
    try file.save([episode, book, row("undated", position: 5, at: nil), row("unplaced", position: nil, at: 1)])
    #expect(file.load() == [book, episode])

    let other = WatchServerProgressFile(directory: directory, accountStamp: try accountStamp(account: "b", server: "s"))
    #expect(other.load().isEmpty)
  }

  @Test func anUnreadableFileIsReplacedByTheNextSave() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("not json".utf8).write(to: root.appendingPathComponent("places.json"))
    let file = WatchServerProgressFile(directory: root, accountStamp: try accountStamp(account: "a", server: "s"))
    #expect(file.load().isEmpty)
    try file.save([row("book", position: 300, at: 9_000)])
    #expect(file.load().count == 1)
  }

  @Test func onlyTheNewestRowsAreKept() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = WatchServerProgressFile(directory: root, accountStamp: try accountStamp(account: "a", server: "s"))
    let count = WatchServerProgressFile.maximumRows + 10
    try file.save((1...count).map { row("book-\($0)", position: 1, at: Double($0)) })
    let loaded = file.load()
    #expect(loaded.count == WatchServerProgressFile.maximumRows)
    #expect(loaded.first?.libraryItemID == "book-\(count)")
  }
}
