import Foundation
import GRDB
import Persistence
import TestSupport
import Testing

@testable import ABSApi
@testable import SyncEngine

/// The phone: its database file, downloads and Keychain, which outlive the app.
final class SimulatedAccountPhone {
  /// The app offers no sign-in while a removal is unfinished (`RootModel`).
  struct SignInBlocked: Error {}

  static let serverURL = URL(string: "https://accounts.example.test")!

  let clock = FakeSyncClock(now: Date(timeIntervalSince1970: 1_800_000_000))
  let server: SimulatedAccountServer
  let tokens = SimulatedKeychain()
  let filesURL: URL
  private let scope: OnDiskDatabaseScope
  private(set) var database: AppDatabase
  /// The app for whoever is signed in.
  private(set) var app: SimulatedAccountApp?
  /// Signed out in this process. Their clients live on while a request of theirs does.
  private(set) var retired: [SimulatedAccountApp] = []

  init(scope: OnDiskDatabaseScope) throws {
    self.scope = scope
    let clock = clock
    server = SimulatedAccountServer(now: { clock.now() })
    filesURL = scope.directoryURL.appendingPathComponent("Downloads", isDirectory: true)
    database = try scope.open()
  }

  /// The sign-in screen's own services. Its clients are new each time and tied to no account, and its
  /// removal has no running services to stop.
  func setup() -> AccountLifecycleService {
    let link = SimulatedAccountLink(server: server, sender: nil)
    let clock = clock
    let makeClient: AccountRemovalCoordinator.ClientFactory = { server, tokens in
      ABSClient(server: server, httpClient: link, tokenStore: tokens, now: { clock.now() })
    }
    let removal = AccountRemovalCoordinator(
      tokenStore: tokens, journalStore: AccountRemovalJournalStore(database: database),
      accountRemover: AccountRemover(database: database), clientFactory: makeClient, downloadsRootURL: filesURL)
    return AccountLifecycleService(
      tokenStore: tokens, accountDAO: AccountDAO(database: database),
      accountEndpointDAO: AccountEndpointDAO(database: database), accountRemover: AccountRemover(database: database),
      clientFactory: makeClient, removalCoordinator: removal)
  }

  /// Signs in from the sign-in screen, then gives the account its book and a finished download.
  @discardableResult
  func signIn(_ user: SimulatedUser) async throws -> SimulatedAccountApp {
    let setup = setup()
    guard try await setup.isRemovalPending() == false else { throw SignInBlocked() }
    let server = ValidatedServer(serverURL: Self.serverURL, serverVersion: "2.35.1", isPlainHTTP: false)
    try await setup.login(server: server, username: user.rawValue, password: "password")
    retireApp()
    let app = try SimulatedAccountApp(phone: self, user: user)
    self.app = app
    try await app.addDownloadedBook()
    return app
  }

  /// Starts the app again: finishes a removal cut short, then opens the account if there is one.
  @discardableResult
  func launch() async throws -> SimulatedAccountApp? {
    try await setup().resumeRemovalIfNeeded()
    guard let record = try AccountDAO(database: database).fetch() else { return nil }
    let user = try #require(SimulatedUser.allCases.first { $0.userID == record.serverUserId })
    let app = try SimulatedAccountApp(phone: self, user: user)
    self.app = app
    return app
  }

  /// Once a sign-out has finished, the app is back at its sign-in screen.
  func retireApp() {
    if let app {
      app.link.retire()
      retired.append(app)
    }
    app = nil
  }

  /// The app is killed, and the phone is as the next launch finds it. The database closes first, so
  /// what was still running records nothing more.
  func kill() async throws {
    let dying = retired + [app].compactMap(\.self)
    for app in dying {
      app.link.cut()
      await app.coordinator.teardown()
    }
    scope.close(database)
    for app in dying { await app.endOperations() }
    app = nil
    retired = []
    database = try scope.open()
  }

  func followFeed() async throws {
    let now = clock.now()
    try await database.writeAsync { db in
      var feed = RSSFeedRecord(feedURL: "https://feed.example.test/show", title: "Show", subscribedAt: now)
      try feed.insert(db)
    }
  }

  func followedFeeds() async throws -> Int {
    try await database.readAsync { db in try RSSFeedRecord.fetchCount(db) }
  }

  /// What every file under the downloads folder holds.
  func fileContents() throws -> [Data] {
    guard let paths = FileManager.default.enumerator(at: filesURL, includingPropertiesForKeys: [.isRegularFileKey])
    else { return [] }
    return try paths.compactMap { $0 as? URL }
      .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
      .map { try Data(contentsOf: $0) }
  }
}

/// One run of the app for a signed-in account, wired as `AppEnvironment+AccountComposition` wires it:
/// one client, tied to the account, behind the lifecycle, the removal and every service.
final class SimulatedAccountApp: Sendable {
  let user: SimulatedUser
  let accountID: Int64
  let account: TokenAccount
  let link: SimulatedAccountLink
  let client: ABSClient
  let authEvents: RecordedAccountEvents
  let coordinator: DownloadCoordinator
  let removal: AccountRemovalCoordinator
  let lifecycle: AccountLifecycleService
  /// Who each answer said was signed in.
  let profiles = Locked<[String]>([])
  let signOutError = Locked<(any Error)?>(nil)
  /// What it has started that has not ended.
  private let running = Locked<[SimulatedAccountOperation]>([])
  private let sending: SimulatedDrain
  private let clock: FakeSyncClock
  private let database: AppDatabase
  private let outbox: OutboxStore
  private let downloads: DownloadStore
  private let files: DownloadFileStore

  init(phone: SimulatedAccountPhone, user: SimulatedUser) throws {
    let (clock, database, server) = (phone.clock, phone.database, phone.server)
    let record = try #require(try AccountDAO(database: database).fetch())
    let accountID = try #require(record.id)
    let account = try record.credentialTokenAccount
    let link = SimulatedAccountLink(server: server, sender: user)
    let tokens = SimulatedProcessTokens(store: phone.tokens, link: link)
    let authEvents = RecordedAccountEvents(isWarranted: {
      guard let pair = try? tokens.load(for: account) else { return false }
      return server.canRenew(pair) == false
    })
    let client = ABSClient(
      server: try ABSServerConfig(url: try record.activeServerURL), httpClient: link, tokenStore: tokens,
      boundAccount: account, authEventObserving: authEvents, now: { clock.now() })
    let downloads = try DownloadStore(database: database)
    let files = try DownloadFileStore(
      rootURL: phone.filesURL, fileAttributes: InertFileAttributes(), downloadStore: downloads)
    let coordinator = DownloadCoordinator.make(
      client: client, database: database, downloadStore: downloads, downloadFileStore: files,
      backgroundTransferring: FakeBackgroundTransferring(), downloadPreferences: FakeDownloadPreferences(),
      networkConditions: FakeNetworkConditions(), freeSpaceReporting: FakeFreeSpaceReporting(),
      now: { clock.now() })
    let outbox = try OutboxStore(database: database)
    let drainer = OutboxDrainer(
      outboxStore: outbox, database: database, absClient: client, account: account, accountId: accountID,
      clock: { clock.now() })
    let sending = SimulatedDrain { await drainer.drainOutbox(now: clock.now(), randomUnit: { 0.5 }) }
    let removal = AccountRemovalCoordinator(
      tokenStore: tokens, journalStore: AccountRemovalJournalStore(database: database),
      accountRemover: AccountRemover(database: database), clientFactory: { _, _ in client },
      downloadCoordinator: coordinator, drainOutboxBeforeRemoval: { await sending.runUntilStuck(signIn: link.signIn) },
      // Never reached: see `runUntilStuck`.
      outboxDrainBound: .seconds(60), downloadsRootURL: phone.filesURL)
    self.user = user
    self.accountID = accountID
    self.account = account
    self.link = link
    self.authEvents = authEvents
    self.sending = sending
    self.client = client
    self.coordinator = coordinator
    self.removal = removal
    lifecycle = AccountLifecycleService(
      tokenStore: tokens, accountDAO: AccountDAO(database: database),
      accountEndpointDAO: AccountEndpointDAO(database: database), accountRemover: AccountRemover(database: database),
      clientFactory: { _, _ in client }, removalCoordinator: removal)
    self.clock = clock
    self.database = database
    self.outbox = outbox
    self.downloads = downloads
    self.files = files
  }

  func addDownloadedBook() async throws {
    let accountID = accountID
    let libraryID = try await database.writeAsync { db -> Int64 in
      var library = LibraryRecord(
        accountId: accountID, serverLibraryId: "library-1", mediaType: "book", name: "Library")
      try library.insert(db)
      return library.id!
    }
    let item = try await ItemDAO(database: database).upsertAsync(
      ItemRecord(
        accountId: accountID, libraryId: libraryID, serverItemId: SimulatedUser.itemID, mediaKind: "book",
        title: "Book", sortTitle: "book"))
    let itemID = try #require(item.id)
    let contents = user.fileContents
    let path = DownloadFileStore.destinationRelativePath(
      accountId: accountID, itemId: itemID, podcastEpisodeId: nil, orderIndex: 0, serverFileIno: "file-1",
      mimeType: "audio/mpeg")
    let row = try downloads.enqueue(
      accountId: accountID, itemId: itemID, serverFileIno: "file-1", orderIndex: 0, destinationRelativePath: path,
      expectedBytes: Int64(contents.count), expectedMimeType: "audio/mpeg", fileDurationSeconds: 60)
    let downloadID = try #require(row.id)
    _ = try await downloads.transitionAsync(downloadId: downloadID, to: .downloading)
    let arrived = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try contents.write(to: arrived)
    _ = try files.completeTransfer(
      downloadId: downloadID, temporaryFileURL: arrived,
      response: DownloadTransferResponse(
        httpStatusCode: 200, mimeType: "audio/mpeg", contentLength: Int64(contents.count)))
  }

  /// Listens on to the next of this person's places, and leaves it queued.
  func listen(_ listening: Int) throws {
    _ = try outbox.enqueueProgress(
      accountId: accountID, entityKey: SimulatedUser.itemID, podcastEpisodeId: nil, coalescingKey: "progress",
      localSequence: Int64(listening),
      payload: OutboxProgressPayload(
        currentTime: user.place(listening), isFinished: false, accumulatedDeltaSeconds: 5))
  }

  func waitingEdits() throws -> Int {
    try outbox.fetchQueued(accountId: accountID, entityKey: SimulatedUser.itemID).count
  }

  func signInAgain(as other: SimulatedUser? = nil) async throws {
    try await lifecycle.reauthenticate(username: (other ?? user).rawValue, password: "password")
    link.startNewSignIn()
    await coordinator.handleSuccessfulReauthentication()
  }

  // MARK: - What runs beside the history

  /// The operations that have not ended.
  var operations: [SimulatedAccountOperation] {
    let others = running.withValue { running in
      running.removeAll { $0.isFinished }
      return running
    }
    return others + [sending.unfinished].compactMap(\.self)
  }

  /// Whether a drain has yet to end. A second one would only wait for it.
  var isSending: Bool { sending.unfinished != nil }

  /// Sends what is queued, up to `hold` if there is one.
  @discardableResult
  func send(hold: SimulatedAccountOperation.Hold? = nil) async -> SimulatedAccountOperation {
    let operation = sending.start(hold: hold, signIn: link.signIn)
    await settle(operation)
    return operation
  }

  /// Asks the server who is signed in, as a screen in front might, on the client the drain uses.
  @discardableResult
  func readProfile(hold: SimulatedAccountOperation.Hold? = nil) async -> SimulatedAccountOperation {
    let (client, account, profiles) = (client, account, profiles)
    return await start(hold: hold) {
      guard let profile = try? await client.fetchUserProfile(account: account) else { return }
      profiles.withValue { $0.append(profile.id) }
    }
  }

  /// Signs out as the listener confirmed. Returns once it is done or something has stopped it.
  func signOut(hold: SimulatedAccountOperation.Hold? = nil) async -> SimulatedAccountOperation {
    let (lifecycle, signOutError) = (lifecycle, signOutError)
    return await start(hold: hold) {
      do { try await lifecycle.logout() } catch { signOutError.value = error }
    }
  }

  private func start(
    hold: SimulatedAccountOperation.Hold?, _ work: @escaping @Sendable () async -> Void
  ) async -> SimulatedAccountOperation {
    let operation = SimulatedAccountOperation(hold: hold, signIn: link.signIn)
    running.withValue { $0.append(operation) }
    operation.start(work)
    await settle(operation)
    return operation
  }

  private func settle(_ operation: SimulatedAccountOperation) async {
    await operation.waitUntilSettled()
    guard operation.isJoined else { return }
    // It joins on its way back into the client, which these calls queue behind.
    for _ in 0..<8 { _ = await client.isReauthenticationRequired(for: account) }
  }

  /// Lets one held request go, and waits for all that was waiting for it.
  func release(_ operation: SimulatedAccountOperation) async {
    operation.release()
    await settle(operation)
    for waiting in operations {
      waiting.resume(joinedTo: operation)
      await settle(waiting)
    }
  }

  fileprivate func endOperations() async {
    let ending = operations
    for operation in ending { operation.release() }
    for operation in ending { await operation.waitUntilFinished() }
  }
}

/// The phone's Keychain, which can say how many sign-ins it holds.
final class SimulatedKeychain: TokenStoring {
  private let pairs = Locked<[TokenAccount: TokenPair]>([:])

  var count: Int { pairs.value.count }
  func save(_ tokens: TokenPair, for account: TokenAccount) { pairs.withValue { $0[account] = tokens } }
  func load(for account: TokenAccount) -> TokenPair? { pairs.value[account] }
  func clear(for account: TokenAccount) { pairs.withValue { $0[account] = nil } }
}

/// The Keychain as one process sees it. A dead process changes nothing in it.
struct SimulatedProcessTokens: TokenStoring {
  let store: SimulatedKeychain
  let link: SimulatedAccountLink

  func save(_ tokens: TokenPair, for account: TokenAccount) throws {
    try link.checkAlive()
    store.save(tokens, for: account)
  }

  func load(for account: TokenAccount) throws -> TokenPair? { store.load(for: account) }

  func clear(for account: TokenAccount) throws {
    try link.checkAlive()
    store.clear(for: account)
  }
}

/// The app's one drain at a time.
final class SimulatedDrain: Sendable {
  private let drain: @Sendable () async -> Void
  private let last = Locked<SimulatedAccountOperation?>(nil)

  init(_ drain: @escaping @Sendable () async -> Void) { self.drain = drain }

  var unfinished: SimulatedAccountOperation? { last.value.flatMap { $0.isFinished ? nil : $0 } }

  func start(hold: SimulatedAccountOperation.Hold?, signIn: Int) -> SimulatedAccountOperation {
    let operation = SimulatedAccountOperation(hold: hold, signIn: signIn)
    last.value = operation
    operation.start(drain)
    return operation
  }

  /// For a sign-out, which gives the drain five seconds. A drain that nothing holds ends well inside
  /// that and one that is held never would, so this returns at once in place of the wait.
  func runUntilStuck(signIn: Int) async {
    guard unfinished == nil else { return }
    await start(hold: nil, signIn: signIn).waitUntilSettled()
  }
}

/// Counts the times the app asked for a new sign-in.
final class RecordedAccountEvents: AuthEventObserving {
  private struct State {
    var requests = 0
    var unwarranted = 0
  }

  private let state = Locked(State())
  private let isWarranted: @Sendable () -> Bool

  /// - Parameter isWarranted: whether the server has in fact ended the stored sign-in.
  init(isWarranted: @escaping @Sendable () -> Bool) { self.isWarranted = isWarranted }

  var signInRequests: Int { state.value.requests }
  /// Requests for a new sign-in while the stored one still worked.
  var unwarranted: Int { state.value.unwarranted }

  func authEvent(_ event: AuthEvent) async {
    guard case .reauthenticationRequired = event else { return }
    let isWarranted = isWarranted()
    state.withValue {
      $0.requests += 1
      if isWarranted == false { $0.unwarranted += 1 }
    }
  }
}
