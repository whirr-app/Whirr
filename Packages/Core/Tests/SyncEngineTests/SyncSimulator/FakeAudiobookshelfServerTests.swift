import ABSApi
import Foundation
import TestSupport
import Testing

/// Holds the simulator's fake server to what a real one did. Each case replays one scenario from
/// `sync-simulator-server-conformance.json` (audiobooks) or `sync-simulator-media-conformance.json`
/// (ebooks, mixed-format books and episodes), measured on 2.35.1 and 2.39.0 by
/// `Scripts/sync-simulator-server-probe.py`, over the fake's own HTTP routes.
@Suite("Fake Audiobookshelf server matches the measured one")
struct FakeAudiobookshelfServerTests {
  @Test("replays a measured scenario", arguments: try ServerConformanceFixture.allScenarios())
  func replaysMeasuredScenario(_ scenario: ServerConformanceFixture.Scenario) async throws {
    let replay = ServerConformanceReplay(duration: try ServerConformanceFixture.duration(), scenario: scenario)
    for (index, step) in scenario.steps.enumerated() {
      let observed = try await replay.perform(step.send)
      #expect(observed == step.observed, "\(scenario.name), step \(index): \(step.send.op)")
    }
    #expect(await replay.server.unsupported.isEmpty)
  }

  @Test("the fixtures were measured on the supported floor and the current release")
  func fixturesNameTheirServers() throws {
    let fixtures = try ServerConformanceFixture.Name.allCases.map(ServerConformanceFixture.load)
    #expect(fixtures.map(\.measuredOn) == [["2.35.1", "2.39.0"], ["2.35.1", "2.39.0"]])
    #expect(fixtures.map(\.scenarios.count) == [68, 42])
  }

  @Test("the open-session list is absent, and an unknown route is reported")
  func unknownRoutesAreReported() async throws {
    let server = FakeAudiobookshelfServer(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let openList = await server.respond(to: ServerConformanceReplay.request(.get, "/api/sessions/open"))
    #expect(openList.statusCode == 404)
    #expect(await server.unsupported.isEmpty)

    let unknown = await server.respond(to: ServerConformanceReplay.request(.get, "/api/tags"))
    #expect(unknown.statusCode == 404)
    #expect(await server.unsupported == ["GET /api/tags"])
  }

  @Test("a deleted row leaves the progress list")
  func deletedRowLeavesTheProgressList() async throws {
    let server = FakeAudiobookshelfServer(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    await server.patchProgress(itemID: "book-1", update: .init(currentTime: 600))
    #expect(try await listedRows(server).map { $0["id"] as? String } == ["progress-1"])
    #expect(await server.deleteProgress(rowID: "progress-1"))
    #expect(try await listedRows(server).isEmpty)
  }

  private func listedRows(_ server: FakeAudiobookshelfServer) async throws -> [[String: Any]] {
    let response = await server.respond(to: ServerConformanceReplay.request(.get, "/api/me"))
    let object = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
    return try #require(object?["mediaProgresses"] as? [[String: Any]])
  }
}
