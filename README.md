<p align="center">
  <img src="App/Whirr/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" alt="">
</p>

<h1 align="center">Whirr</h1>

<p align="center">
  A free, open-source app for podcasts and <a href="https://www.audiobookshelf.org/">Audiobookshelf</a><br>
  for iPhone, iPad and Apple Watch.
</p>

<p align="center">
  <a href="https://apps.apple.com/app/whirr/id6804774216"><img src="https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/en-us?size=250x83" alt="Download on the App Store" width="150"></a>
</p>

<p align="center">
  <a href="https://whirrapp.uk/">Website</a> ·
  <a href="https://whirrapp.uk/support.html">Getting started</a> ·
  <a href="https://github.com/whirr-app/Whirr/issues">Report a problem</a>
</p>

<p align="center">
  <img src="site/img/home-framed.webp" width="30%" alt="Audiobooks in progress and recently added books on Home">
  <img src="site/img/podcasts-framed.webp" width="30%" alt="Orbital Lunch podcast episodes with playback and download controls">
  <img src="site/img/player-framed.webp" width="30%" alt="Dr Jekyll and Mr Hyde playing with chapter controls and a sleep timer">
</p>

## Podcasts without a server

Choose **Podcasts** when you first open Whirr. Search for a show, paste in a feed address
or import your subscriptions from an OPML file. There's no account to set up.

<p align="center">
  <img src="site/img/podcast-library-framed.webp" width="38%" alt="Followed podcasts in Whirr’s library">
  <img src="site/img/podcast-show-framed.webp" width="38%" alt="Episodes of Night Train in Whirr">
</p>

## Your Audiobookshelf library

Sign in and your audiobooks appear alongside the podcasts you already follow. You keep
your downloads and your place in each episode. You can also read DRM-free EPUBs from
your library.

If you're a server admin, **Save to Server** lets you keep a single episode or move a whole
subscription. If you move a show, you pick which older episodes to keep. Audiobookshelf
downloads new ones as they come out.

<p align="center">
  <img src="site/img/abs-library-framed.webp" width="38%" alt="Audiobooks and recent podcast episodes together on Home">
  <img src="site/img/abs-save-framed.webp" width="38%" alt="Save to Server confirmation for a Field Notes episode">
</p>

Whirr needs iOS or iPadOS 26 or later. For a server library you'll need Audiobookshelf 2.35.1
or later.

## Finding your place

Fell asleep halfway through a chapter? If you track your sleep in Apple Health, **Sleep Rewind**
can take you back to just before you nodded off. Your sleep data stays on your device.

Got distracted? **Look Back** shows the last few minutes of your audiobook as text.
Tap the last sentence you remember to play from there. Look Back currently supports English.

<p align="center">
  <img src="site/img/sleep-rewind-framed.webp" width="38%" alt="Whirr offers to rewind Treasure Island by 27 minutes">
  <img src="site/img/look-back-framed.webp" width="38%" alt="Look Back highlights the passage playing from 40 seconds earlier in Treasure Island">
</p>

You can listen in the car with CarPlay or leave your phone at home and play a downloaded book
on your Apple Watch. If you listen offline, Whirr syncs your place with Audiobookshelf when
you reconnect.

<p align="center">
  <img src="site/img/watch-playback.webp" width="30%" alt="Treasure Island playing directly on Apple Watch">
  <img src="site/img/watch-remote.webp" width="30%" alt="Apple Watch controlling Fireside Stories on iPhone">
  <br>
  <em>Playing on Watch (left) and controlling playback on iPhone (right).</em>
</p>

## Reading and listening

If you have the English audiobook and a matching DRM-free EPUB in Audiobookshelf,
**Read from Here** opens the ebook at the sentence you're hearing. **Listen from Here**
starts the audio from the page you're on.

**Read Along** highlights each sentence as you listen and turns the pages for you.

<p align="center">
  <img src="site/img/read-from-here-framed.webp" width="38%" alt="Read from Here and Read Along in the Alice in Wonderland player">
  <img src="site/img/read-along-framed.webp" width="38%" alt="Read Along highlights the sentence being read in Alice in Wonderland">
</p>

## Skipping podcast adverts

Turn on ad skipping in Settings and download a few episodes of a show. Whirr looks for adverts
that crop up more than once. It does this on your device and may miss an advert the first
time it plays.

You can mark a missed advert in the transcript to help Whirr recognise it next time. If it skips
part of the programme, tap **Undo**. Transcripts are currently available in English.

<p align="center">
  <img src="site/img/mark-ad-framed.webp" width="38%" alt="A sponsor read selected in the Fireside Stories transcript, ready to mark as an ad">
  <img src="site/img/skip-ad-framed.webp" width="38%" alt="Whirr skips 27 seconds of adverts and offers Undo in the player">
</p>

## Privacy

Whirr has no analytics, advertising or accounts of its own. If you turn on iCloud sync, your
podcast subscriptions and listening progress sync through your private iCloud database.

Apple provides the podcast listings when you search the directory or browse by genre.

[Privacy policy](docs/legal/privacy-policy.md) · [How Whirr handles credentials](docs/SECURITY.md)

## Issues and support

Use [GitHub Issues](https://github.com/whirr-app/Whirr/issues) to report a bug or suggest a
feature. The templates ask for your Whirr and iOS versions and, if you use Audiobookshelf,
the server version.

I publish each release here as a single commit. The development history is private, so I don't
accept pull requests.

## Source code

Each snapshot contains the SwiftUI app and its Swift packages. The [code map](codemap.md)
shows where to find a feature. For a closer look, start with the [architecture](docs/ARCHITECTURE.md),
[offline sync](docs/SYNC-SPEC.md) or [testing guide](docs/TESTING.md).

| Path | Purpose |
|---|---|
| `App/Whirr/` | SwiftUI screens, app composition, and iOS-only adapters |
| `Packages/Core/` | Domain, persistence, sync, model, and design-system targets |
| `App/WhirrTests/` | App composition and presentation tests |
| `docs/` | Architecture, API, sync, security, and testing contracts, plus decision records |
| `docs/legal/` | Privacy policy |
| `site/` | Home, support and privacy pages, published at <https://whirrapp.uk> |

<details>
<summary>Building Whirr and installing it on your own device</summary>

You need Xcode 26.6 or later. Swift packages resolve on first open. The Core package builds and
tests without a simulator:

```sh
swift test --package-path Packages/Core
Scripts/check-format.sh
```

The app itself:

```sh
xcodebuild \
  -project App/Whirr.xcodeproj \
  -scheme Whirr \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

That build is unsigned and runs only in the Simulator.

### Installing on your own iPhone

You are welcome to build Whirr for your own devices. It is not a supported path, so please
report bugs only from the App Store build. The project is set up to sign as the App Store
build, and that signing uses capabilities a personal account cannot get. In Xcode:

1. **Signing.** For each of the Whirr, WhirrWidgetsExtension and WhirrWatch Watch App targets,
   open Signing & Capabilities and choose your own team.
2. **Bundle identifiers.** Replace `com.remoteconcern.whirr` with a prefix you own, keeping the
   suffixes: the app is `<prefix>`, the widget `<prefix>.WhirrWidgets`, the Watch app
   `<prefix>.watchkitapp`. Then set the Watch target's `WKCompanionAppBundleIdentifier` build
   setting to `<prefix>`.
3. **CarPlay.** Delete the CarPlay Audio entitlement from the Whirr target. Apple grants it per
   developer on request, so signing fails while it is there.
4. **iCloud and push.** On a free Apple ID, also delete the iCloud and Push Notifications
   capabilities from the Whirr target; a paid account can keep them only with an iCloud container of
   its own, which also means changing the container identifier in
   `App/Whirr/PodcastCloudSyncComposition.swift`. Without them, leave **iCloud Sync** (Settings,
   under Podcast Data) off: it needs CloudKit and will not work in your build.
5. **App group.** Either rename `group.com.remoteconcern.whirr` to a group you own, in the Whirr
   and WhirrWidgetsExtension capabilities and in
   `Packages/Core/Sources/WidgetProtocol/WidgetStorageLayout.swift`, or delete the App Groups
   capability from both targets. Without it the app works, but the widgets show nothing.

Then choose your device as the run destination and press Run. Builds signed with a free Apple ID
expire after seven days; run again from Xcode to renew. Everything else (playback, downloads,
offline use, EPUB, podcasts by RSS, the Watch app) needs no special capability.

</details>

## Licence

Whirr is free software under the [GNU General Public License, version 3](LICENSE)
(GPL-3.0-only). You may use, study, modify and share it, including builds of it, provided anything
you distribute is also under GPL-3.0 with its source available.

The licence covers the code, not the name. A modified or redistributed build must not be called
Whirr or use the Whirr icon; see [NOTICE](NOTICE). Third-party packages keep their own licences.
