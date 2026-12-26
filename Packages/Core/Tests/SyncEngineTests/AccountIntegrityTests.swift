import AppModel
import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

@Suite struct AccountIntegrityTests {
  @MainActor @Test func restoredWelcome() async throws {
    let h = try AccountRemovalTestHarness()
    try ReleasedSchemaFixture.committedStoreBytes().write(to: h.databaseURL)
    let db = try h.openDatabase()
    let id = ReleasedSchemaFixture.RowID.account
    try await db.writeAsync { d in
      try d.execute(sql: "DELETE FROM accountRemovalJournal")
      try d.execute(sql: "DELETE FROM accountEndpoint")
      try d.execute(sql: "DELETE FROM account WHERE id <> ?", arguments: [id])
      try d.execute(sql: "UPDATE account SET serverBaseURL = 'https://books.example.test'")
    }
    let dao = AccountDAO(database: db)
    let endpoints = AccountEndpointDAO(database: db)
    _ = try endpoints.insert(accountId: id, normalizedURL: h.serverBaseURL, preferred: true)
    _ = try endpoints.insert(accountId: id, normalizedURL: "https://second.example.test", preferred: false)
    let headers = InMemoryCustomHeaderStore()
    let second = URL(string: "https://second.example.test")!
    try headers.save(try CustomHeaders(["X-Proxy": "synthetic"]), for: second)
    let coordinator = h.makeCoordinator(database: db, customHeaderStore: headers)
    let lifecycle = AccountLifecycleService(
      tokenStore: h.tokenStore, accountDAO: dao, accountEndpointDAO: endpoints,
      accountRemover: AccountRemover(database: db), customHeaderStore: headers, removalCoordinator: coordinator)
    #expect(!lifecycle.isAuthenticated)
    #expect(try dao.fetch() != nil)
    let before = try await db.readAsync { try Int.fetchOne($0, sql: "SELECT count(*) FROM playbackBookmark") }
    #expect(before == 1)
    let pending = try await db.readAsync { try Int.fetchOne($0, sql: "SELECT count(*) FROM outboxOperation") }
    #expect(pending == 2)
    let setup = SetupFlowModel(accountLifecycle: lifecycle)
    let success = await setup.clearStaleAccountForPodcastsOnly()
    #expect(!success)
    #expect(try dao.fetch() != nil)
    #expect(try await db.readAsync { try Int.fetchOne($0, sql: "SELECT count(*) FROM outboxOperation") } == pending)
    #expect(try await db.readAsync { try Int.fetchOne($0, sql: "SELECT count(*) FROM playbackBookmark") } == before)
    let restored = try #require(try setup.podcastsOnlyAccount())
    #expect(restored.server == h.serverBaseURL)
    #expect(await setup.clearStaleAccountForPodcastsOnly(confirming: restored.clientUUID))
    #expect(await h.transport.requests.isEmpty)
    #expect(try await coordinator.isRemovalPending() == false)
    #expect(await coordinator.recordedStepsForTesting().contains(.journalWritten))
    #expect(try dao.fetch() == nil)
    let after = try await db.readAsync { try Int.fetchOne($0, sql: "SELECT count(*) FROM playbackBookmark") }
    #expect(after == 0)
    let remaining = try await db.readAsync { try Int.fetchOne($0, sql: "SELECT count(*) FROM outboxOperation") }
    #expect(remaining == 0)
    #expect(try headers.load(for: second) == nil)
  }

  @MainActor @Test func unavailableTokenDoesNotAuthorizeDeletion() async throws {
    let h = try AccountRemovalTestHarness()
    let db = try h.openDatabase()
    let id = try await h.seedSignedInAccount(database: db, withDownloadFile: true)
    let tokens = FakeTokenStoring()
    let coordinator = h.makeCoordinator(database: db, tokenStore: tokens)
    let lifecycle = AccountLifecycleService(
      tokenStore: tokens, accountDAO: AccountDAO(database: db),
      accountEndpointDAO: AccountEndpointDAO(database: db), accountRemover: AccountRemover(database: db),
      removalCoordinator: coordinator)
    let setup = SetupFlowModel(accountLifecycle: lifecycle)
    let choice = try #require(try setup.podcastsOnlyAccount())
    tokens.stubLoadFailure(FakeTokenStoring.Failure())
    #expect(throws: FakeTokenStoring.Failure.self) { try setup.podcastsOnlyAccount() }
    #expect(await setup.clearStaleAccountForPodcastsOnly(confirming: choice.clientUUID) == false)
    tokens.stubLoadFailure(nil)
    let account = try #require(try h.fetchAccountRow(database: db))
    tokens.seed(TokenPair(accessToken: "new", refreshToken: nil), for: try account.credentialTokenAccount)
    #expect(await setup.clearStaleAccountForPodcastsOnly(confirming: choice.clientUUID) == false)
    #expect(try h.fetchAccountRow(database: db)?.id == id)
    #expect(await coordinator.recordedStepsForTesting().isEmpty)
  }

  enum Timing: CaseIterable, Sendable {
    case failedClear, pending, removed, replaced, duplicate, headerless, credentialProof
  }

  @Test(arguments: Timing.allCases)
  func addressChangesRespectOwnership(_ timing: Timing) async throws {
    let h = try AccountRemovalTestHarness()
    let db = try h.openDatabase()
    let id = try await h.seedSignedInAccount(database: db)
    let dao = AccountEndpointDAO(database: db)
    _ = try dao.insert(accountId: id, normalizedURL: h.serverBaseURL, preferred: true)
    let gate = AccountRemovalCancellationGate()
    let headers = ToggleClearHeaderStore()
    let url = URL(string: "https://second.example.test")!
    let service = AccountEndpointService(
      accountDAO: AccountDAO(database: db), accountEndpointDAO: dao,
      tokenStore: h.tokenStore, customHeaderStore: headers,
      serverConfigFactory: ABSServerConfigFactory(customHeaderStore: headers),
      candidateClientFactory: { config, tokens in
        ABSClient(server: config, httpClient: LateProfile(gate: gate), tokenStore: tokens, customHeaderStore: headers)
      },
      refreshLiveTokens: { _ in throw APIError.transport })
    let winner = try CustomHeaders(["X-Proxy": "winner"])
    headers.shouldFailClear = false
    if timing == .headerless { try headers.save(winner, for: url) }
    let original = try #require(try h.fetchAccountRow(database: db))
    let tokenAccount = try original.credentialTokenAccount
    if timing == .credentialProof { try h.tokenStore.clear(for: tokenAccount) }
    let task = Task {
      if timing == .credentialProof {
        return try await service.add(
          url: url, customHeaders: ["X-Proxy": "synthetic"],
          credentials: .password(username: "reader", password: "test"))
      }
      return try await service.add(url: url, customHeaders: timing == .headerless ? [:] : ["X-Proxy": "synthetic"])
    }
    await gate.waitUntilBlocked()
    let coordinator = h.makeCoordinator(database: db, customHeaderStore: headers)
    switch timing {
    case .headerless, .failedClear:
      await gate.release()
      let added = try await task.value
      if timing == .headerless {
        #expect(try headers.load(for: url) == nil)
        return
      }
      headers.shouldFailClear = true
      let endpointID = try #require(added.id)
      await #expect(throws: AccountEndpointError.localPersistenceFailed) { try await service.remove(id: endpointID) }
      #expect(try dao.fetchAll(accountId: id).count == 2)
      headers.shouldFailClear = false
      await h.stubSuccessfulLogout()
      try await h.makeCoordinator(database: try h.openDatabase(), customHeaderStore: headers).confirmRemoval()
      #expect(try headers.load(for: url) == nil)
      return
    case .duplicate:
      _ = try dao.insert(accountId: id, normalizedURL: url.absoluteString, preferred: false)
      try headers.save(winner, for: url)
    case .pending:
      await coordinator.setCrashAfterStepForTesting(.journalWritten)
      await #expect(throws: AccountRemovalCoordinator.SimulatedCrashForTesting.self) {
        try await coordinator.confirmRemoval()
      }
    case .removed, .replaced, .credentialProof:
      await h.stubSuccessfulLogout()
      try await coordinator.confirmRemoval()
      if timing == .replaced {
        let next = try await h.seedSignedInAccount(database: db)
        _ = try dao.insert(accountId: next, normalizedURL: url.absoluteString, preferred: true)
        try headers.save(winner, for: url)
      }
    }
    await gate.release()
    await #expect(throws: AccountEndpointError.self) { try await task.value }
    if timing == .pending {
      await h.stubSuccessfulLogout()
      try await h.makeCoordinator(database: db, customHeaderStore: headers).resumeIfNeeded()
    }
    if timing == .credentialProof { #expect(try h.tokenStore.load(for: tokenAccount) == nil) }
    let expected = timing == .duplicate || timing == .replaced ? winner : nil
    #expect(try headers.load(for: url) == expected)
    if timing != .duplicate { #expect(try dao.fetchAll(accountId: id).isEmpty) }
  }
}
