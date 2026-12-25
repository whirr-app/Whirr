# ADR 0022: Watch episode copies are device-owned, so the Watch works without an account

- Status: **Accepted** (2026-12-16).
- Date: 2026-12-16
- Supersedes in part: [ADR 0019](0019-watch-offline-rss-episodes.md) Decision 5.
- Amends: [ADR 0009](0009-standalone-podcasts-and-private-cloud-state.md) (the Watch is no longer
  out of scope for podcasts-only mode) and the podcasts-only plan's POM-D1, POM-OD5 and §6.11.

## Context

Podcasts-only mode is live: Whirr runs on the phone with followed shows and no Audiobookshelf
server. The Watch is useless in that mode. The phone hides every Watch action, and the Watch keeps
received RSS episodes per Audiobookshelf account (ADR 0019 Decision 5), refuses to accept or play
them without a sign-in, and clears them on sign-out.

Since ADR 0020, the Watch fetches each enclosure itself and the phone owns the desired set. Nothing
about an RSS copy needs an Audiobookshelf account: the offer, inventory, enclosure download, store
and native progress report are all keyed by the Watch's install id, not by an account.

## Decision

1. **Received RSS copies, their native progress journal and the Watch's storage budget are
   device-owned.** The Watch keeps one store for its lifetime under
   `ApplicationSupport/WatchDevice/ReceivedEpisodes`, fenced by a device stamp derived from its
   install id. It accepts offers, downloads, plays and reports listens with or without an
   Audiobookshelf account. Signing out on the Watch removes Audiobookshelf data only. This
   reverses ADR 0019 Decision 5.
2. **The Audiobookshelf download store shares the one budget.** Its usage is recorded before the
   device store admits anything at launch, and set to zero when it is removed.
3. **Existing copies are migrated by keeping their listens.** Legacy per-account journals are
   imported into the device journal and the legacy directories removed. The audio is not moved;
   the phone re-offers every wanted copy, as it already does for a Watch whose store is empty.
4. **The device stamp is a Watch-to-paired-phone identity, never an account.** It is accepted by
   the phone only on a playing report that names a native episode, and only when it matches the
   install id the phone already holds from that Watch's inventory. It never reaches handoff,
   pending progress, artwork or any Audiobookshelf path.
5. **The phone learns the Watch app's capabilities per install, not per account.** A status report
   with no account stamp still says what the app can do. Whether the Watch is signed in, and to
   which account, stays account-keyed.
6. **The phone's RSS desired set survives its own Audiobookshelf sign-out.** `rssWatchCopy` is
   device-owned like the follows it points at, which already survive a sign-out (ADR 0009), so
   signing out of Audiobookshelf on the phone leaves the set, its generation and its saved download
   report alone, and the Watch keeps those episodes. Only the account's Audiobookshelf send state
   goes. Unfollowing a show or removing an episode still removes its copy.

ADR 0019's other decisions stand: the phone is the only writer of RSS episode state, no RSS-origin
traffic beyond ADR 0020's enclosure fetch is added, and a Watch RSS stack remains not planned.

## Consequences

- A podcasts-only listener can send, keep and play episodes on the Watch, and the phone shows
  Watch actions and an Apple Watch settings row in that mode.
- On a Watch shared by two Audiobookshelf accounts over time, received episodes are no longer
  separated by account. They are public-feed audio the paired phone chose to send (private feeds
  are never offered, ADR 0020), carry no credential, and stay backup-excluded with
  `completeUntilFirstUserAuthentication`. The account fence protected nothing secret here.
- Copies already on a Watch download once more after the update; listens are kept.
- A Watch signed in to Audiobookshelf while the phone is podcasts-only gets no concurrent-start
  pause for native episodes (its playing report is account-stamped); listens still reconcile.
