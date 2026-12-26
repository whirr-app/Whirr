import ABSApi
import Foundation
import Persistence

extension PlaybackSessionCoordinator {
  public func startSession(itemID: String, episodeID: String?) async throws -> PreparedPlayback {
    try await serialized {
      try await self.startForAFreshPlayer(itemID: itemID, episodeID: episodeID)
    }
  }

  /// The caller loads its player from this start; every other start leaves the player where it is.
  /// A title just left keeps its place, for a late report from it.
  private func startForAFreshPlayer(itemID: String, episodeID: String?) async throws -> PreparedPlayback {
    let prepared = try await performStart(itemID: itemID, episodeID: episodeID)
    if let active = activePlaybackItem,
      knownPlayerPlace(
        accountId: active.accountId, itemRowId: active.itemRowId, episodeRowId: active.episodeRowId) != nil
    {
      lastPlayerPlace = nil
    }
    return prepared
  }

  /// Off the device-keyed serialization chain: it starts and closes no session, only re-stamps a
  /// header for the active one. On the chain, a stalled `/play` or `/close` would hold up the call
  /// a stalled listener is waiting on. Actor isolation still covers the `preparedBySessionID`
  /// update below.
  public func renewStreamAuthorization() async throws -> PlaybackStreamAuthorization? {
    guard let accountRecord = try? await accountDAO.fetchAsync(), let accountId = accountRecord.id
    else { return nil }
    guard let active = try? await sessionStore.fetchActiveSessionAsync(accountId: accountId),
      active.closePending == false, let sessionId = active.id
    else { return nil }
    // A local session's tracks are app-container file URLs that never carried a Bearer; renewing
    // for one would spend a token rotation on a resource that cannot 401.
    if let prepared = preparedBySessionID[sessionId], prepared.source == .local { return nil }

    let account = try tokenAccount(for: accountRecord)
    let renewed = try await client.renewPlaybackStreamAuthorization(account: account)
    restampCachedPreparation(sessionId: sessionId, with: renewed)
    return renewed
  }

  /// Off the serialization chain, as above. Not gated on a session: a streamed book's track URLs
  /// outlive the session that returned them.
  public func streamAuthorization(renewing: Bool) async throws -> PlaybackStreamAuthorization? {
    guard let accountRecord = try? await accountDAO.fetchAsync(), let accountId = accountRecord.id
    else { return nil }
    let account = try tokenAccount(for: accountRecord)
    guard renewing else { return try await client.currentPlaybackStreamAuthorization(account: account) }

    let renewed = try await client.renewPlaybackStreamAuthorization(account: account)
    // The rotation just made the player's cached stamp stale: keep an open streamed session's
    // cache in step, or its next idempotent `startSession` spends the player's own renewal.
    if let active = try? await sessionStore.fetchActiveSessionAsync(accountId: accountId),
      active.closePending == false, let sessionId = active.id,
      preparedBySessionID[sessionId]?.source == .streaming
    {
      restampCachedPreparation(sessionId: sessionId, with: renewed)
    }
    return renewed
  }

  /// An idempotent `startSession` for the active item returns its cached preparation verbatim;
  /// handing back a credential a renewal replaced would undo the renewal.
  private func restampCachedPreparation(sessionId: Int64, with renewed: PlaybackStreamAuthorization) {
    guard let prepared = preparedBySessionID[sessionId] else { return }
    preparedBySessionID[sessionId] = PreparedPlayback(
      itemID: prepared.itemID, episodeID: prepared.episodeID, startPosition: prepared.startPosition,
      duration: prepared.duration, tracks: prepared.tracks, chapters: prepared.chapters,
      source: prepared.source, streamAuthorization: renewed)
  }

  // MARK: - Start / switch / resume

  func performStart(itemID: String, episodeID: String?) async throws -> PreparedPlayback {
    let context = try await resolveStartContext(itemID: itemID, episodeID: episodeID)

    // A fully-downloaded item always plays as a complete local session, even online (see the
    // ARCHITECTURE.md decision log). Resolved before constructing a `TokenAccount` or touching
    // the network, so the local resume path below never does either.
    let resolution = try await resolveSource(
      accountId: context.accountId, itemID: itemID, itemRowId: context.itemRowId,
      episodeRowId: context.episodeRowId)

    if case .streaming = resolution {
      await onlineRecovery?.value
      guard !isQuiescedForLogout else { throw PlaybackCoordinatorError.quiescedForLogout }
    }
    if let prepared = await resumeInPlaceIfPossible(
      resolution: resolution, itemID: itemID, episodeID: episodeID,
      accountId: context.accountId, itemRowId: context.itemRowId, episodeRowId: context.episodeRowId)
    {
      return prepared
    }

    let closedLocalSession = try await closeActiveLocalSessionIfPresent(accountId: context.accountId)
    switch resolution {
    case .local(let material):
      try await closeActiveSessionIfPresent(accountId: context.accountId, waitForServer: false)
      return try await startFreshLocalSession(
        accountId: context.accountId, itemID: itemID, itemRowId: context.itemRowId, episodeID: episodeID,
        episodeRowId: context.episodeRowId, material: material)
    case .streaming(let wasDemotedFromCompleteLocal):
      let account = try tokenAccount(for: context.accountRecord)
      try await closeActiveSessionIfPresent(accountId: context.accountId, waitForServer: true)
      // Trigger for draining an offline session closed while conditions are non-offline. Fires
      // only when this call closed a locally-active offline session and is now starting a
      // streaming session, not on every streaming start.
      if closedLocalSession {
        await requestLocalSessionUploadDrain()
      }
      do {
        return try await performOnlineStart(
          itemID: itemID, episodeID: episodeID, accountRecord: context.accountRecord,
          accountId: context.accountId, account: account, itemRowId: context.itemRowId,
          episodeRowId: context.episodeRowId)
      } catch {
        // An item demoted from a complete local download (the integrity sweep found it missing)
        // streams as a first attempt; if that fails too there is no way to play it, which
        // deserves a distinct error. Likewise a never-downloaded item with the server unreachable:
        // no retry can succeed until it returns, so not the generic "Try again.".
        if wasDemotedFromCompleteLocal
          || PlaybackStartFailureClassification.isServerUnreachable(error)
        {
          throw PlaybackCoordinatorError.unplayableOffline(itemID: itemID)
        }
        throw error
      }
    }
  }

  private func resolveStartContext(
    itemID: String, episodeID: String?
  ) async throws -> (
    accountRecord: AccountRecord, accountId: Int64, itemRowId: Int64, episodeRowId: Int64?
  ) {
    guard isQuiescedForLogout == false else {
      throw PlaybackCoordinatorError.quiescedForLogout
    }
    // A switch's freeze-former-session step reads the session's `globalPosition`, so the
    // accumulated tick must be durable first. Whatever session is active next starts its
    // throttle fresh.
    flushPendingProgressTick()
    progressThrottle.reset()
    cachedOnlineTickTarget = nil
    guard let accountRecord = try? await accountDAO.fetchAsync(), let accountId = accountRecord.id else {
      throw PlaybackCoordinatorError.notAuthenticated
    }
    guard let itemRow = try? await itemDAO.fetchOneAsync(accountId: accountId, serverItemId: itemID),
      let itemRowId = itemRow.id
    else {
      throw PlaybackCoordinatorError.unknownItem(itemID)
    }
    let episodeRowId: Int64?
    if let episodeID {
      guard
        let episode = try? await podcastEpisodeDAO.fetchOneAsync(
          itemId: itemRowId, serverEpisodeId: episodeID),
        episode.accountId == accountId,
        let resolvedEpisodeRowId = episode.id
      else {
        throw PlaybackCoordinatorError.unknownPodcastEpisode(
          itemID: itemID, episodeID: episodeID)
      }
      episodeRowId = resolvedEpisodeRowId
    } else {
      episodeRowId = nil
    }

    let nextPlaybackItem = ActivePlaybackItem(
      itemID: itemID, episodeID: episodeID, itemRowId: itemRowId, episodeRowId: episodeRowId,
      accountId: accountId)
    // Recorded here rather than on each success path because every one means this item plays
    // next, and a `performStart` that throws past this point produces no playback and so no
    // ticks for this marker to admit. An idempotent restart keeps the existing displaced slot
    // because it displaced no new item.
    if activePlaybackItem != nextPlaybackItem {
      displacedPlaybackItem = activePlaybackItem
    }
    // A fresh start supersedes whatever the last stop retired: a straggler for it is stale from
    // here, and `displacedPlaybackItem` is the slot that covers switches.
    retiredPlaybackItem = nil
    unarmedPlaybackCandidate = nil
    activePlaybackItem = nextPlaybackItem
    return (
      accountRecord: accountRecord, accountId: accountId, itemRowId: itemRowId,
      episodeRowId: episodeRowId
    )
  }

  private func resumeInPlaceIfPossible(
    resolution: SourceResolution, itemID: String, episodeID: String?, accountId: Int64,
    itemRowId: Int64, episodeRowId: Int64?
  ) async -> PreparedPlayback? {
    // Local resume: the requested item is already this device's active offline session.
    // Idempotent, with no fresh session and no network, like the online resume below but
    // recovered from the database rather than the in-memory cache.
    if case .local(let material) = resolution,
      let activeLocal = try? await sessionStore.fetchActiveOfflineSessionAsync(accountId: accountId),
      activeLocal.itemId == itemRowId,
      activeLocal.podcastEpisodeId == episodeRowId,
      let activeLocalId = activeLocal.id
    {
      // Listening and seeking save the session's place and the item's progress together, so a
      // larger difference means the item moved elsewhere (a pull) after this sitting was cut off.
      // An explicit finish moves both, so it is checked for itself. Returning nil closes the
      // sitting, which uploads its listening, and starts afresh.
      let saved = try? await mediaProgressDAO.fetchCurrentAsync(
        accountId: accountId, identity: Self.progressIdentity(itemRowId: itemRowId, episodeRowId: episodeRowId))
      if let saved,
        saved.isFinished || abs(saved.currentTime - activeLocal.globalPosition) > PlaybackTick.activityMoveTolerance
      {
        return nil
      }
      let prepared = PreparedPlayback(
        itemID: itemID, episodeID: episodeID, startPosition: activeLocal.globalPosition,
        duration: material.duration, tracks: material.tracks, chapters: material.chapters,
        source: .local)
      preparedBySessionID[activeLocalId] = prepared
      return prepared
    }

    // Online resume: the requested item is already this device's locally-active, cleanly-open
    // online session. Idempotent, no second `/play`.
    if case .streaming = resolution,
      let existing = try? await sessionStore.fetchActiveSessionAsync(accountId: accountId),
      existing.itemId == itemRowId,
      existing.podcastEpisodeId == episodeRowId,
      existing.closePending == false,
      let existingId = existing.id,
      let cached = preparedBySessionID[existingId]
    {
      return cached
    }
    return nil
  }

  /// The ordinary online `/play` flow. The resume and switch-freeze prelude lives in
  /// `performStart`, shared with the local path.
  private func performOnlineStart(
    itemID: String, episodeID: String?, accountRecord: AccountRecord, accountId: Int64, account: TokenAccount,
    itemRowId: Int64, episodeRowId: Int64?
  ) async throws -> PreparedPlayback {
    let options = StartPlaybackSessionOptions(
      deviceID: accountRecord.clientUUID,
      clientVersion: deviceMetadata.clientVersion,
      manufacturer: deviceMetadata.manufacturer,
      model: deviceMetadata.model,
      clientName: deviceMetadata.clientName,
      deviceName: deviceMetadata.deviceName,
      // Always direct play. Left unset, the server transcodes (`playMethod: 2`) to a single
      // `/hls/{sessionId}/output.m3u8` track only a retrying, socket-listening hls.js client can
      // consume: `HlsRouter` answers `404` for every segment ffmpeg has not written (including all
      // before the session's start position) and recovers via a `stream_reset` socket event.
      // `AVPlayer` neither retries a `404` nor speaks that protocol, so it fails the item at once.
      // Direct play is also the one-track-per-file shape the engine was measured on
      // (ARCHITECTURE.md); it needs the Bearer header on every track URL (`streamAuthorization`).
      forceDirectPlay: true
    )

    // Never opened: a `/play` failure here has nothing local to compensate for.
    let playbackSession = try await client.startPlaybackSession(
      account: account, itemID: itemID, episodeID: episodeID, options: options)

    // `forceDirectPlay` is a request, not a guarantee. A server that transcodes anyway returns a
    // playlist `AVPlayer` cannot consume, and the failure looks like a broken item rather than an
    // unsupported one. Check the shape here, where the just-opened server session can still be
    // compensated, rather than at the engine. Nothing local exists yet beyond `/play`.
    if Self.isUnusablePlaybackShape(playbackSession) {
      _ = try? await client.closePlaybackSession(account: account, sessionID: playbackSession.id)
      throw PlaybackCoordinatorError.unusableStream
    }

    // Minted after `/play` because that call runs the account's single-flight refresh when the
    // access token has expired, so stamping afterwards carries the token that authorised this
    // session rather than the one that failed.
    let streamAuthorization: PlaybackStreamAuthorization
    do {
      streamAuthorization = try await client.makePlaybackStreamAuthorization(account: account)
    } catch {
      _ = try? await client.closePlaybackSession(account: account, sessionID: playbackSession.id)
      throw error
    }

    // Persist the session id as soon as `/play` returns 200, before any further preparation, so
    // a crash on the next line still leaves a recoverable session id.
    let startedAt = clock.now()
    let started: PlaybackSessionRecord
    do {
      started = try await sessionStore.startSessionAsync(
        accountId: accountId,
        clientSessionId: generateClientSessionID(),
        itemId: itemRowId,
        podcastEpisodeId: episodeRowId,
        duration: playbackSession.duration,
        startedAt: startedAt
      )
    } catch {
      _ = try? await client.closePlaybackSession(account: account, sessionID: playbackSession.id)
      throw error
    }
    guard let sessionId = started.id,
      let confirmed = try? await sessionStore.setServerSessionIdAsync(
        sessionId: sessionId, serverSessionId: playbackSession.id)
    else {
      _ = try? await client.closePlaybackSession(account: account, sessionID: playbackSession.id)
      throw PlaybackCoordinatorError.persistenceFailed
    }

    let startPosition = await resolveStartPosition(
      account: account,
      accountId: accountId,
      itemID: itemID,
      episodeID: episodeID,
      itemRowId: itemRowId,
      episodeRowId: episodeRowId,
      incomingCurrentTime: playbackSession.currentTime,
      duration: playbackSession.duration
    )

    // Stricter than ABSApi: a track it considered usable (a resolved stream) can still be
    // unusable for PlayerCore's global-timeline placement if its index, offset or duration never
    // arrived. Zero surviving tracks is malformed here even though `/play` succeeded.
    let tracks = playbackSession.audioTracks.compactMap(PreparedPlaybackTrack.init(track:))
    guard tracks.isEmpty == false else {
      let closeTick = PlaybackSessionClose(
        globalPosition: startPosition, deltaSecondsSinceLastSend: 0,
        localSequence: confirmed.lastLocalSequence, now: clock.now())
      _ = try? await sessionStore.closeAsync(sessionId: sessionId, tick: closeTick)
      await performFinalizationDrainRequest()
      throw PlaybackCoordinatorError.unusableStream
    }

    let chapters = playbackSession.chapters.map(PreparedPlaybackChapter.init(chapter:))
    let prepared = PreparedPlayback(
      itemID: itemID,
      episodeID: episodeID,
      startPosition: startPosition,
      duration: playbackSession.duration,
      tracks: tracks,
      chapters: chapters,
      streamAuthorization: streamAuthorization
    )
    preparedBySessionID[sessionId] = prepared
    return prepared
  }

  /// Whether a `/play` response is a shape this client cannot play.
  ///
  /// `playMethod` is the primary signal: `0` is DIRECTPLAY and `2` is TRANSCODE, confirmed against
  /// live servers. Any non-zero value is refused (DIRECTSTREAM and LOCAL
  /// are not requested or supported). The track shape is an independent check for when
  /// `playMethod` did not decode: a transcode session's single `/hls/{sessionId}/output.m3u8`
  /// track passes the stream resolver (same-origin) but the engine cannot use it.
  static func isUnusablePlaybackShape(_ session: PlaybackSession) -> Bool {
    if let playMethod = session.playMethod, playMethod != 0 { return true }
    return session.audioTracks.contains { track in
      let path = track.stream.url.path.lowercased()
      return path.hasSuffix(".m3u8") || path.contains("/hls/")
    }
  }

  /// /play has no timestamp. A disagreement needs an identity-scoped observation before
  /// it can replace a cached position. A missing play field is not a reset.
  private func resolveStartPosition(
    account: TokenAccount, accountId: Int64, itemID: String, episodeID: String?,
    itemRowId: Int64, episodeRowId: Int64?,
    incomingCurrentTime: Double?, duration: Double?
  ) async -> Double {
    let identity = Self.progressIdentity(itemRowId: itemRowId, episodeRowId: episodeRowId)
    let play = incomingCurrentTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    guard let local = try? await mediaProgressDAO.fetchCurrentAsync(accountId: accountId, identity: identity)
    else { return play ?? 0 }
    guard let play, play != local.currentTime,
      (try? await mediaProgressDAO.hasPendingStartWrite(accountId: accountId, identity: identity)) == false
    else { return local.currentTime }

    let current = ProgressMergePolicy.CurrentState(
      currentTime: local.currentTime, isFinished: local.isFinished,
      serverUpdatedAt: local.serverUpdatedAt, localSequence: local.localSequence, originKey: local.originKey)
    // Without a previously observed row id a GET cannot establish deletion. Keep the
    // existing conflict path without delaying a guarded start in that case.
    let proposed = ProgressMergePolicy.IncomingObservation(
      currentTime: play, isFinished: local.isFinished, serverUpdatedAt: nil,
      originKey: ProgressMergePolicy.serverOriginKey)
    let guarded = progressMerge.resolve(current: current, incoming: proposed, duration: duration) == .needsResolution
    let fetched: MediaProgress?? =
      if guarded && local.serverProgressId == nil { nil } else {
        await checkedProgress(account: account, itemID: itemID, episodeID: episodeID)
      }
    if let latest = try? await mediaProgressDAO.fetchCurrentAsync(accountId: accountId, identity: identity),
      latest != local
    {
      return latest.currentTime
    }
    let row = fetched ?? nil
    if let row, row.libraryItemID != itemID || row.episodeID != episodeID { return local.currentTime }
    let reset =
      fetched != nil
      && ProgressResetEvidence.isEvidenced(
        storedProgressID: local.serverProgressId, storedServerUpdatedAt: local.serverProgressUpdatedAt,
        observedRowIDs: row.map { [$0.serverProgressID] } ?? [],
        winnerStartedAt: row?.startedAt, snapshotIsComplete: true)
    let position = row?.currentTime ?? (reset && row == nil ? 0 : play)
    guard position.isFinite, position >= 0 else { return local.currentTime }
    // `/play` carries no finish flag; a verified row does.
    let isFinished = reset ? false : (row?.isFinished ?? local.isFinished)
    let incoming = ProgressMergePolicy.IncomingObservation(
      currentTime: position, isFinished: isFinished,
      serverUpdatedAt: row?.lastUpdate, originKey: ProgressMergePolicy.serverOriginKey,
      signalsExplicitResetOrUnfinished: reset)
    switch progressMerge.resolve(current: current, incoming: incoming, duration: duration) {
    case .needsResolution:
      _ = try? await mediaProgressDAO.recordConflictAsync(
        accountId: accountId, identity: identity, serverCurrentTime: position,
        serverIsFinished: isFinished, serverUpdatedAt: row?.lastUpdate, detectedAt: clock.now())
    case .applyServer:
      let lastLocal = local.origin == .local ? local.lastActivityAt : nil
      let baseline = max(local.serverUpdatedAt ?? .distantPast, lastLocal ?? .distantPast)
      let newer = row?.lastUpdate.map { $0.epochMilliseconds > baseline.epochMilliseconds } ?? false
      guard row == nil || row?.currentTime != nil, reset || newer else { break }
      return
        (try? await mediaProgressDAO.applyVerifiedStart(
          accountId: accountId, identity: identity, expected: local, position: position,
          isFinished: isFinished, reset: reset, stamp: row?.lastUpdate)) ?? local.currentTime
    case .keepLocal, .rejectStale:
      break
    }
    return local.currentTime
  }

  /// Outer nil means inconclusive. An inner nil is a confirmed 404.
  private func checkedProgress(
    account: TokenAccount, itemID: String, episodeID: String?
  ) async -> MediaProgress?? {
    let client = client
    let timeout = resetCheckTimeout
    let fetched: MediaProgress?? = await withTaskGroup(of: MediaProgress??.self) { group in
      group.addTask {
        // Not `try?`: it would flatten a failed read into the missing row that is evidence.
        do {
          return .some(
            try await client.fetchMediaProgress(
              account: account, libraryItemID: itemID, episodeID: episodeID))
        } catch {
          return .none
        }
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(timeout))
        return .none
      }
      let first = await group.next() ?? .none
      group.cancelAll()
      return first
    }
    return fetched
  }
}

extension PreparedPlaybackTrack {
  /// `nil` when `index`/`startOffset`/`duration` did not survive ABSApi's own (looser) decode.
  /// Unusable for PlayerCore's global-timeline placement even though the stream resolved.
  fileprivate init?(track: PlaybackSessionAudioTrack) {
    guard let index = track.index, let startOffset = track.startOffset, let duration = track.duration else {
      return nil
    }
    self.init(
      index: index, startOffset: startOffset, duration: duration, url: track.stream.url,
      mimeType: track.mimeType, title: track.title)
  }
}

extension PreparedPlaybackChapter {
  fileprivate init(chapter: PlaybackChapter) {
    self.init(id: chapter.id, start: chapter.start, end: chapter.end, title: chapter.title)
  }
}
