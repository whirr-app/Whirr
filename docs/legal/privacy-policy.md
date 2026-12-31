# Whirr — Privacy Policy

**Last updated:** 27 December 2026

Whirr is an iPhone and iPad app that plays podcasts on its own and connects to [Audiobookshelf](https://www.audiobookshelf.org), a self-hosted media server. This policy describes what Whirr does with your information.

## The short version

**Whirr collects no data about you.** There is no Whirr server, no account with the developer, no analytics, no telemetry, and no third-party crash reporting or advertising code in the app. Nothing you do in Whirr is transmitted to the developer. Following a podcast in Whirr contacts the hosts of its feed, episodes and artwork; those services receive ordinary network metadata and are governed by their own policies. Optional tips are processed by Apple through the App Store; Whirr receives no payment or personal information.

If you turn on iCloud Sync for podcasts, Whirr keeps your podcast subscriptions and listening state in your own private iCloud database, which Apple runs. The developer cannot read it. See iCloud Sync for podcasts below.

You do not have to take that on trust. The source code of every released version is published at <https://github.com/whirr-app/Whirr>, so the absence of analytics, telemetry, and tracking code can be checked directly.

## There is no developer-operated service

Whirr does not have a backend. You can use it with **your own** Audiobookshelf server, whose address you enter during setup, or for podcasts alone with no server at all: choose **Podcasts** on the Welcome to Whirr screen. You can connect an Audiobookshelf server later from Settings. When you use a server, signing in, browsing your server library, streaming, server-hosted downloads, artwork, and listening-progress sync go to that server. When you follow a podcast directly in Whirr, with or without a server, Whirr contacts the hosts of that podcast's feed, episodes and artwork. It never sends your Audiobookshelf credentials to them.

The developer has no access to that server, its contents, or any traffic between it and your device. Your relationship with that server is governed by whoever runs it, which in the ordinary case is you.

## Podcast search

Add Podcast and the podcasts-only Search tab use Apple’s podcast directory. In the podcasts-only Search tab, typing looks in your library on this device. When Search is connected to your Audiobookshelf server, typing searches that server, and Apple’s directory is asked only when you tick Include Podcast Directory, for that search alone. Submitting a name, ticking that box or tapping a genre sends the term or genre and your device’s region to Apple’s iTunes Search API. Submitting a supported Apple Podcasts or Overcast show link sends the show ID to Apple for lookup. Apple’s privacy policy applies to these requests. Whirr keeps directory results in memory only. Opening Search or Add Podcast makes no directory request. Previewing a feed contacts the feed provider directly.

## iCloud Sync for podcasts

iCloud Sync for podcasts is off by default. Nothing is sent to iCloud until you turn on Podcast Data › iCloud Sync in Whirr's podcast settings on that device. When it is on, Whirr uses Apple's CloudKit to keep the following in the private database of your iCloud account:

- the RSS podcasts you follow, including their feed addresses, titles and authors, and your show order;
- your podcast settings, overall and for each show;
- each episode's playback position, played and dismissed state, title and feed identifiers;
- Saved for Later and the last episode you played; and
- a random identifier for this installation of Whirr, used to order changes between devices.

This data is stored in your iCloud storage and counts toward your quota; Apple's privacy policy governs it. There is still no Whirr server, and the developer has no access to it. Every value except a version number is stored as a CloudKit encrypted field, and becomes end-to-end encrypted if you turn on Advanced Data Protection for iCloud. Record names that are derived from your data are keyed hashes, so they do not reveal which podcasts you follow.

Your Audiobookshelf server address, account, library and progress, passwords, tokens, feed passwords, downloaded audio, artwork and diagnostics are never synced.

Turning sync off stops syncing and keeps your data on the device and in iCloud. Delete Podcast Data from iCloud removes the iCloud copy without changing what is on your devices.

## Episodes sent to Apple Watch

When you send an RSS episode to Apple Watch, your iPhone passes the Watch the episode's title, show title, chapters, length, listening position and download address, using Apple's WatchConnectivity between your own paired devices. The Watch then downloads the episode itself from the podcast's media host, which receives ordinary network metadata as it would from your iPhone. Episodes from private feeds, which need a password or key, are never sent to the Watch. Your feed passwords, Audiobookshelf server, account and tokens are never sent for this.

When you send an audiobook or an Audiobookshelf podcast episode to Apple Watch, your iPhone passes the Watch only which title it is, its name and author or show, and its size. The Watch then downloads it from your Audiobookshelf server using its own sign-in, as it does for a download you start on the Watch. Your iPhone sends no password, token or download address for this, and the Watch acts only on a request from the same Audiobookshelf account it is signed in to.

The Watch tells your iPhone which episodes and books it holds, including ones you downloaded on the Watch itself, how their downloads are going, how much of its storage they use and where you are in each, so both devices show the same state. Removing a title deletes its copy from the Watch. Signing out of Whirr on the Watch deletes the audiobooks and Audiobookshelf episodes on it, but keeps episodes of podcasts you follow in Whirr, which do not belong to a server account. Nothing about this reaches the developer.

## Podcast backup files

Whirr writes a backup file when you use Create Backup, or, if you turn on Back Up Automatically, when you open the app, at most once a day. Both are optional, and you choose where the files go. If you choose a folder in a cloud service, that service stores them. The file is plain, unencrypted JSON containing the feed addresses of the podcasts you follow, your podcast settings, your listening state and history, and the ads Whirr has learned to skip, stored as numerical fingerprints that cannot be turned back into words or sound. It never contains passwords, feed passwords, tokens, Audiobookshelf data, transcripts or audio. Some private feed addresses include an access key, so treat backup files as private. Whirr never sends a backup to the developer.

## What is stored on your device

| Data | Where it is kept | Notes |
|---|---|---|
| Server address and account identity | App container | Never leaves the device except to reach that server |
| Access and refresh tokens | iOS Keychain | Device-only; explicitly excluded from iCloud and desktop backups |
| Your account password | **Not stored** | Used once to sign in, then discarded |
| Library metadata and listening progress | Local database in the app container | Protected with iOS file protection |
| Downloaded audiobooks, server-hosted podcasts, and books | App container | Excluded from iCloud backup; removed on sign-out |
| Podcasts you follow in Whirr, and their downloads | App container | Belong to the device, not a server account; kept when you sign out and removable in the app |
| Episodes and audiobooks sent to Apple Watch | Whirr's container on the Watch | Removed when you remove the title and, unless you choose to keep them, when podcasts you follow in Whirr finish playing. Audiobooks and Audiobookshelf episodes are also removed when you sign out on the Watch; sign-out keeps episodes of podcasts you follow in Whirr. Your iPhone forgets the audiobooks and Audiobookshelf episodes it sent when you sign out on the iPhone |
| Transcripts of downloaded podcast episodes, and what Whirr learns to skip ads | App container | Made on this device and never sent to the developer. Transcripts are excluded from iCloud backup and deleted with the download; learned ads are kept until they expire or you forget them, and are included in device backups and podcast backup files |
| Titles and other details shown in Spotlight and Siri, on iOS 27 or later | Apple's on-device system stores | See Siri, Spotlight and Shortcuts below |
| Cover artwork cache | App container | Account-owned server artwork clears on sign-out; device-owned RSS cache follows its subscription |
| App-wide display preferences | iCloud key-value storage | A fixed allowlist of non-sensitive settings only — never server addresses, account identity, credentials, tokens, library contents, or media |
| When you fell asleep, read from the Health app, when Rewind to When I Fell Asleep is on | **Not stored** | Read on this iPhone to offer to play from that point, then discarded; never sent anywhere |
| Which part of a book played when, when Rewind to When I Fell Asleep is on | Local database in the app container | Kept for 72 hours and deleted when you turn the setting off; never sent anywhere |
| Text of an audiobook transcribed for Look Back, or to find where you fell asleep | **Not stored** | Transcribed on this device from your downloaded copy or, for Look Back, the audio streamed from your server, and kept in memory only, then discarded; never written to storage or sent anywhere |
| Podcast subscriptions and listening state, when iCloud Sync is on | Your private iCloud database | Encrypted CloudKit fields; see iCloud Sync for podcasts |

## Diagnostics

Whirr uses Apple's MetricKit to record local performance, crash, and responsiveness information. It stays on your device and is **never uploaded** — not to the developer, not to anyone.

Settings › About › Report a Problem can build a diagnostics file from that information and from Whirr's own recent activity record. The file is only ever shared by you, through the system share sheet, to a destination you choose; the app never sends it anywhere on its own. You can read the whole file in the app before sharing it. Logging out deletes it.

That file, and every log or error message Whirr writes, never contains your server address, account name, passwords, tokens, authorization headers, or the titles of anything in your library.

## Tracking and advertising

Whirr does not track you. It contains no advertising identifier (IDFA), no App Tracking Transparency prompt, no advertising or attribution SDK, and no analytics SDK of any kind. No data is shared with data brokers or advertising networks, and no user profile is built for any purpose.

## Links out of the app

An EPUB you read may contain external links. Whirr opens one only after you confirm it, only for `http`, `https`, `mailto`, and `tel` addresses, and only by handing it to the appropriate system app. Once a link opens elsewhere, that destination's own privacy policy applies. All other link types are refused.

## Siri, Spotlight and Shortcuts

The general voice actions, such as resuming, skipping and setting a sleep timer, carry no title, author, account, server, or library information.

On iOS 27 or later, Whirr also lets you find and play your library with Spotlight and Siri. To do that it gives iOS the titles, authors, narrators, series and show names, book counts, release dates, lengths and small cover images of the books, shows and episodes in Whirr. It also tells iOS which book or episode you play, so that iOS can suggest it, which can include showing its title on the Lock Screen. It does not give iOS your server address, account details, passwords, tokens, feed addresses, descriptions, show notes or listening progress. None of this goes to the developer. A shortcut you save may keep a title and sync through your iCloud account. Apple's privacy policy applies to Siri, Spotlight and Shortcuts.

You can exclude Whirr in the iOS Settings app, under Siri › Excluded Apps. When you sign out, Whirr asks iOS to delete what it has given it, then adds back only the podcasts you follow in Whirr. If iOS cannot delete it straight away, titles may stay visible for a time and Whirr tries again the next time it opens.

## Children

Whirr plays the podcasts you choose and a library you supply. It contains no first-party catalogue and shows no advertising. It collects no data from anyone, including children.

## Deleting your data

Signing out of Whirr deletes your stored credentials, the local database for that account, server-hosted downloads, account-owned artwork cache, and any exported diagnostics from the device. Podcasts you follow in Whirr, and their downloads, remain until you remove them in the app. Deleting the app removes everything in its container. Signing out does not turn off iCloud Sync for podcasts or remove its iCloud copy, and neither does deleting the app; use Delete Podcast Data from iCloud for that. Backup files you created stay wherever you saved them.

Because the developer holds no data about you, there is nothing to request, correct, export, or delete from the developer. Requests about your Audiobookshelf library should go to its operator; requests about an RSS feed or media host should go to that service's operator.

## Your rights

Whirr processes no personal data on the developer's behalf, so there is no controller-held data subject to access, rectification, erasure, portability, or objection requests under the UK GDPR, the EU GDPR, or the CCPA/CPRA. Whirr sells no personal information and shares none.

## Changes

If this policy changes, the updated version will be posted at this address with a new "last updated" date. Material changes affecting how the app handles your information will also be noted in the app's release notes.

## Contact

Questions about this policy: <support@whirrapp.uk>
