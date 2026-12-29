# Cabs — plan

An iOS client for [Audiobookshelf](https://www.audiobookshelf.org) (ABS) built around Castro's listening model: new things land in an **Inbox**, you triage them into a **Queue**, and the Queue is the only thing that plays next. Same model for audiobooks and podcast episodes.

Design: [Claude Design canvas](https://claude.ai/artifact/9gLC6BG3tccpLHA7RWvhjU) · source in [`design/project/`](../design/project).

We borrow Castro's interaction model, not its brand: own name, icon, colours and type.

## Concepts

| Castro idea | Cabs | Backed by in ABS |
|---|---|---|
| Inbox | New podcast episodes + books newly added to a library | `recent-episodes`, library items sorted by `addedAt` |
| Queue | One ordered list of books and episodes, the same on every device of the account. Whatever is in progress on the server is in it | Playlists of the account. One belongs to a single library, so it can't hold books and episodes together: each library with something in the Queue has its own, "Cabs Queue", and the description says which places its entries have in the whole Queue ("Places in the Cabs Queue: 1, 2, 4", and the 3 is in another library's). Progress counts too: `GET /api/me/items-in-progress` adds, finishing removes, and removing an entry calls `remove-from-continue-listening`, which removes it everywhere. Queuing something finished or removed puts it back in progress on the server (`PATCH /api/me/progress/…` with `isFinished` and `hideFromContinueListening` both `false`); a finished one goes back to its start |
| Bookmarks | Add, jump to and remove bookmarks in a book | `POST`/`DELETE /api/me/item/:id/bookmark`, `GET /api/me` |
| Archive | Hidden from Inbox; still in Library | Local only (v1) |
| Subscription settings | Per show: new episodes go to Inbox / Queue / Archive, speed, skip intro. Below them, what the server does for the podcast (admins): download new episodes, how often it checks, how many per check, how many it keeps, and a check right now | The first three are local (v1), `shows-<user>.json`. The server's are its own: `PATCH /api/items/:id/media` (`autoDownloadEpisodes`, `autoDownloadSchedule`, `maxNewEpisodesToDownload`, `maxEpisodesToKeep`) and `GET /api/podcasts/:id/checknew` |
| Played | Finished. Mark as Played works on any episode the server has, whether or not it is in the Queue or on the device, not on one only in the feed | `mediaProgress.isFinished`, set with `PATCH /api/me/progress/…` |
| Serials | Finishing an episode of a serial podcast in the Queue (heard to its end, or Mark as Played there) puts the one after it, as the podcast's page lists them oldest first, at the end of the Queue: only that one, and only if it is neither finished nor queued. One only in the feed the server downloads first; for an admin, while the feed can't be read, nothing is queued | The podcast's `metadata.type`, `serial` (the feed's `itunes:type`) |
| Episode artwork | The picture in the episode's own file: read on the device once it is downloaded, and before that from the start of the file on the server (the ID3 tag, fetched with an HTTP `Range` from "Download a Library Item's File"; a tag over 1 MB on Wi-Fi only, over 16 MB never). The podcast's cover otherwise | ABS keeps one cover per podcast and none per episode (the feed's per-episode image isn't stored), so the file is the only source. Only MP3s are read on the server: other formats don't keep the picture at the start |
| Chapters | Titles and times: the chapter bar, the list, sleep at the end of a chapter. A chapter's picture takes the cover's place in the player and its link gets a button | ABS gives `id`, `start`, `end`, `title` per chapter. Pictures and links are read from the audio file with AVFoundation's chapter metadata (measured with MP3/ID3 chapters), for items that are one file and not converted by the server |
| The whole feed | A podcast's page lists every episode of its feed, not only those the server holds (admins; the server reads feeds for them only). Play, Play Next or Play Last on one the server doesn't have makes the server download it first; once it is there it is played or queued, and from the Queue it comes to the device | `POST /api/podcasts/feed` for the list (kept for the run of the app), `POST /api/podcasts/:id/download-episodes`, then `GET /api/libraries/:id/episode-downloads` and the item until the episode is there. Feed and server episodes are matched by feed id, audio address, or title for files put there by hand |
| Find and subscribe | The Search tab, after Castro's: finds podcasts by name, or one by its feed's address (http or https, private feeds too: admins only, as the server's web app does it); a result opens the podcast's page with Subscribe and the feed's episodes. Subscribing adds it to the server, which follows the feed from then on; the newest episode is fetched right away. The page then is the podcast's own (Show Settings, its episodes as they arrive), as in Castro; an episode waiting in the Inbox has Castro's blue dot. What is on the server is searched in the Library tab | `GET /api/search/podcast` (the server asks iTunes; any account), `POST /api/podcasts/feed` (also for an address typed in; a podcast found that way has no artwork until the server has it, since its picture can be anywhere), `POST /api/podcasts`, `POST /api/podcasts/:id/download-episodes` (admins only). Artwork in the search comes straight from Apple's servers: the one thing Cabs fetches that isn't on the user's server, and the sign-in screen says so |
| Speed | Castro's steps: 0.8× to 2.2× by a tenth, on a slider in the player | Local |
| Downloads | The Queue and nothing else is on the device: entering the Queue downloads (on Wi-Fi, or on mobile data too with Settings › Download over cellular; never in Low Data Mode), leaving it or finishing deletes. No download buttons. While a download can't run, the cover's corner and the Queue card say why, as in Castro: "Waiting for Wi-Fi", "Waiting for a connection" (mobile data allowed, but no connection) or "Paused for Low Data Mode" | Local |
| Sleep timer | Castro's steps, a live countdown, and "Sleep timer extended": Play within 10 minutes of the timer stopping playback says so and starts the same timer again. A running timer carries on into the next episode in the Queue; at the end of an episode's last chapter it stops with the next episode loaded. On the lock screen the author's line says when it sleeps ("💤 in 5 mins") | Local |
| Tap row to expand actions | Same: Play · Up next · Queue last · Archive | — |

## Screens (in the design)

1. **Queue** — cards after Castro's (cover with download state, title, time remaining and date, progress as the card's fill). Tap a card for its round action buttons (Play, Mark as Played, Remove); the chevron opens the book or podcast. Drag to reorder, mini player, tab bar.
2. **Inbox** — rows after Castro's (cover, title, length and date, two lines of description). Tap a row for the same round action buttons (Play, Play Next, Play Last, Mark as Played, Archive); Undo toast; Archive all; empty state.
   Podcast and episode screens follow Castro too: a podcast shows its header, a Show Settings button, a search field and its episodes (Newest, Oldest, Queued, Played) as Inbox-style rows; an episode's chevron opens its own screen with the whole description and its actions.
3. **Library** — an A–Z list (cover and title) with a search field and the system's letter index, of the podcasts (the default) or of the books, across all ABS libraries; the choice is a segmented control under the search field and is remembered. Modelled on Castro's Library, without its History, Listening Stats and Sideloads rows.
4. **Player** — after Castro's: two pages swiped between or chosen at the top (cover; sleep timer in Castro's steps of 5 to 60 minutes or end of chapter, and speed), the current chapter between previous/next buttons, ±15/30 s, a scrubber over the whole book or episode with time heard and time left, then AirPlay, chapters (heard ones ticked, the current one with its time left) and bookmarks. Swipes down to close; a strong haptic tap when it starts to open or close and another on arrival.
5. **Book detail** — resume / up next / download, chapter list with played state.
6. **Podcast detail** — per-show routing (Inbox / Queue / Archive), speed, skip intro, episode list with status.
7. **Connect** — server URL check, username + password, SSO.

**Loading**, on every screen: the page opens at once in its final layout. What is known shows right away; what is still on its way has a grey stand-in of the same size (`redacted(reason: .placeholder)`), so nothing moves when it arrives. A cover is a plain square until its picture is there, and the title set in type only when there is no picture. When something has changed on the server, its last cover stays until the new one is there. What the server is doing (fetching an episode) is followed by the session, not by a page, so the Inbox gets a new episode by itself. Descriptions are shown without the page-builder codes some publishers leave in them (WordPress shortcodes).

Built without a design: Search, Settings, Downloads, Bookmarks. Not built: CarPlay, widgets (M7).

## Stack

- **SwiftUI, iOS 17+**, Swift concurrency, `@Observable` models.
- **AVFoundation** for playback; **MediaPlayer** for lock screen / Control Center / remote commands; **AVAudioSession** `.spokenAudio`.
- **JSON files in Application Support** for local state, one per account (Inbox triage, show settings, and a copy of the Queue). Small ordered lists don't need a database.
- **URLSession** (async/await; background session for downloads). No third-party networking.
- **Keychain** for tokens.

## ABS API surface

Auth (ABS ≥ 2.26 issues short-lived access tokens + rotating refresh tokens; target ≥ 2.36, which fixes CVE-2026-73085):

- `POST /login` → user + tokens · `POST /auth/refresh` · `POST /api/authorize` on launch
- SSO: OAuth2 + PKCE via `ASWebAuthenticationSession`, redirect `cabs://oauth`. Server admins must add that URI to *Allowed Mobile Redirect URIs*.
- Refresh on 401, once, then retry; serialize refreshes (single in-flight task) because tokens rotate.

Browse:

- `GET /api/libraries` · `GET /api/libraries/:id/items` (paged, sort, filter) · `GET /api/libraries/:id/personalized` (shelves)
- `GET /api/libraries/:id/recent-episodes` · `GET /api/items/:id?expanded=1` · `GET /api/podcasts/:id/episode/:episodeId` · `GET /api/items/:id/cover`

Playback & progress:

- `POST /api/items/:id/play[/:episodeId]` → playback session (tracks, chapters, start time)
- `POST /api/session/:id/sync` every ~15 s, on pause and on a move while paused · `POST /api/session/:id/close`, with a position only if the server hasn't heard it
- `HEAD /api/session/:id` when a stream fails, and every 3 seconds while it has no audio: once the server can be reached again, the audio is fetched from the same place, in a new session if the server no longer has the old one (it restarted, or 36 hours went by). If the server answers all along, it's fetched again after about 36 seconds in which nothing more came
- `GET /api/me/progress/:id[/:episodeId]` for what is paused here, on Play and on each refresh: listened to elsewhere since?
- Without a session (started offline, or the server took over 3 seconds to answer) or when it no longer has ours: `POST /api/session/local`, just as often, with one id for as long as the item stays in the player
- `PATCH /api/me/progress/:id[/:episodeId]` for mark finished / reset · `POST /api/me/item/:id/bookmark`

Queue:

- `GET /api/playlists/:id`, and `GET /api/libraries/:id/playlists` only to find a playlist: it answers with all of the person's
- `POST /api/playlists` · `POST /api/playlists/:id/item` · `DELETE /api/playlists/:id/item/:itemId[/:episodeId]` · `PATCH /api/playlists/:id` for the order and the places

Live updates: Socket.IO (`user_item_progress_updated`, `item_added`, …) — later; poll on foreground first.

## Architecture

```
Cabs/            the app target, for iOS and macOS: @main and the app delegates, nothing else
CabsKit/         Swift package with everything below; builds for iOS and macOS
├─ App/          AppModel (signed in or not) · Session (client, player and stores for one account)
│                RootView and the tab bar
├─ ABS/          APIClient (endpoints, token refresh) · AuthService · SSOSignIn · models
├─ Player/       Player (AVQueuePlayer over files, downloads or the server's HLS stream)
│                Timeline (one time line over several files) · NowPlaying · player screens
├─ Queue/        QueueStore (ordered list) · ServerQueue (the playlists) · Queue screen
├─ Inbox/        InboxStore (new-item detection, triage) · ShowSettingsStore · Inbox screen
├─ Downloads/    DownloadManager (background URLSession) · ProgressOutbox (unsent listening, where everything stands)
├─ Library/      library, book and podcast screens · Search/ · Settings/ · Connect/
├─ Mac/          the Mac's scenes (window, menu bar, Settings) · menu bar player
└─ Storage/      Keychain. Everything else per account is a JSON file in Application Support
```

Rules that keep it simple:

- **One source of truth per fact.** Progress, finished state, bookmarks and the Queue live on the server; triage and show settings live on the device.
- **Every screen shows the same place.** `ProgressOutbox` has it: the server's last answer, and what was heard, finished or queued again here since. No screen keeps a copy, so a refresh reaches all of them.
- **What is paused here follows the server.** Listened to elsewhere since, it moves to the place reached there; finished or removed there, it leaves the player and the Queue. "Since" goes by the date the server has for the progress (`lastUpdate`): any other than the one after this device's last word. The dates aren't compared with a clock or for which is later, since a session recorded on a device brings that device's date. Play starts the audio at once and asks alongside; until the answer is there, nothing is sent. Without anything listened to or moved here, no place is ever sent.
- **The engine plays whatever is at the top of the Queue.** Play-from-anywhere = "move to top, then play". What was heard to its end leaves the Queue. With nothing after it, it stays in the player, and Play starts it over, at the top of the Queue again. When a sync puts another entry first, what plays goes on, and what is paused makes way for it.
- **One Queue per account.** A sync reads the playlists, puts what was changed here on top, and writes back what is different. The device keeps the server's Queue as it last read or wrote it, so whatever its own has differently was changed here: no clocks, no list of changes, and what two devices did without a connection is all there afterwards. No answer never counts as an empty Queue, since what leaves the Queue loses its download. If another device writes at the same moment, the sync starts over from reading, at most twice. Nothing gets lost by that, but if both set the order, it can come out as neither had it. Every answer about a playlist holds all of it (550 KB with 50 episodes), so a change goes out once there was none for two seconds, or when the app is left.
- **The Queue is on the device.** Every entry is downloaded without asking (on Wi-Fi only unless Settings allows mobile data, and never in Low Data Mode), and a download made that way is removed when its entry leaves the Queue, or, if it is in the player, when it leaves that. Formats that only stream, and accounts without download permission, are skipped.
- **In progress means in the Queue.** Each sync adds what the server lists as in progress (started here or on any other client) and drops what is finished or off the server's Continue Listening list. What the server no longer has leaves the Queue, the Inbox and the device: it is gone from the playlists, each refresh asks about every entry of the Inbox, and so does a play that the server answers with a 404. Taking an entry off the Queue stops it if it is playing and takes it off that list, so it leaves every device's Queue and stays out until it is listened to or queued again.
- **Titles, covers and chapters are the server's.** The Queue, the Inbox and the downloads keep a copy, to work offline. Each refresh brings the copies up to date, and with them what is loaded in the player. For the Queue, all of it comes with the playlists. For the Inbox, the answer about an episode says nothing about its show, so that comes from the list of its library. Chapters are times in the files: a download takes new ones only while its files are as long as the server's.
- **Book time is global.** A multi-file book maps global time ⇄ (track, offset) in one place; chapters and the scrubber use global time.

## Mac

- **One app target for both platforms**, as Apple recommends when both use SwiftUI. What only the Mac has is in `CabsKit/…/Mac`; the rest is shared.
- **The menu bar player is an extra, not the app.** It can be turned off in Settings, and signing in happens in the window, since a menu bar window closes when it loses focus.
- **Closing the window keeps playing; quitting stops** and waits up to three seconds for the server to hear where.
- **Going back to the window counts as coming to the front**, as opening the app does on iPhone: Cabs asks the server what changed. The scene's phase alone doesn't tell, since the window can be seen while another app is in use.
- **In TestFlight only.** Every release uploads a Mac build too, but a Mac version on the App Store takes the place of the iPhone app on Macs, so that waits until its window does everything the iPhone app does.
- **The keychain is the one iOS has** (the data protection keychain), as Apple advises. It needs a provisioning profile, so debug builds use the login keychain.

## Inbox rules

- "New" = a book or episode whose `addedAt` (server time) is after the **watermark**: the newest `addedAt` seen at the last check. The first check only sets it, so the Inbox starts empty instead of holding the whole library, and server time avoids clock skew. Each check looks at the newest 50 per library.
- An item leaves the Inbox when it is queued, archived, started, finished anywhere, or removed from the server.
- Per-show routing applies at detection time: Inbox (default), Queue (append), or Archive.
- Detection runs on launch and on foreground. A background refresh task (`BGAppRefreshTask`) is still to do.
- Every triage can be undone for a few seconds.

## Milestones

✅ = built and tested against a live Audiobookshelf server: package tests on macOS and on the iPhone simulator, plus an end-to-end UI test of the iPhone app (sign in, browse, play, Queue, Inbox, Search, Settings, sign out).

| | Scope | Done when |
|---|---|---|
| M0 ✅ | Xcode project, APIClient, Connect screen (password), Keychain, token refresh | Signs in with a password, survives token expiry, signs out |
| M1 ✅ | Library + detail screens, cover cache | Browse every library on a real server |
| M1b ✅ | SSO sign-in (OAuth + PKCE via `ASWebAuthenticationSession`) | Signs in through an OIDC provider in the dev setup |
| M2 ✅ | PlaybackEngine, mini player + Player, session sync, Now Playing, speed, sleep timer | Plays a multi-file book across track boundaries; progress shows in ABS web UI |
| M3 ✅ | Queue: add, reorder, auto-advance, remove when finished | Finishing an item plays the next one; a book finished on another device drops out |
| M4 ✅ | Inbox: detection, triage, per-show routing, Undo | New episode lands in Inbox; routing rules respected |
| M5 ✅ | Downloads + offline playback + offline progress (sent when back online, unless the server has newer) | Airplane-mode listening syncs when back online |
| M6 ✅ | Search, Settings (skip lengths, default speed), Dynamic Type | Search finds podcasts in the directory and adds them to the server |
| M7 | CarPlay (needs Apple's CarPlay audio entitlement), widgets, background inbox refresh | Needs Xcode: new targets |
| M8 | Mac app: ✅ menu bar player, a Mac build in each release; a window laid out for the Mac is to do | Everything the iPhone app does works in a Mac window |

## Risks to spike early (in M0/M2)

- **Multi-file books:** handled in M2 with `AVQueuePlayer`, one item per file; crossing and seeking across files is covered by a live test. Gapless hand-off still needs a listen on a device.
- **Formats AVPlayer can't play, or can't keep exact time in while streaming** (WMA; Ogg and Opus in Ogg): played as the server's HLS transcode, the track's `contentUrl` handed to AVPlayer as is. The server answers 404 for segments it hasn't converted yet and AVPlayer then fails the item, so the first attempt can fail; Cabs says so and playing again works (see [UPSTREAM.md](UPSTREAM.md), item 8). Such items can't be downloaded.
- **Token rotation:** concurrent requests racing a refresh, and recovering after the app was suspended mid-refresh.
- **Self-hosted networking:** plain-HTTP LAN servers (ATS `NSAllowsLocalNetworking`), self-signed certs, reverse-proxy subpaths (`/audiobookshelf`).

- **Downloads finishing in the background:** the session (and its download manager) is created at launch by the app delegate, so a background relaunch can hand over finished downloads. Still to confirm on a real device.
- **Offline listening, and syncs that failed:** kept as a local session and sent with `POST /api/session/local`, tried again at every sync while it goes on, so the server counts the time listened and decides itself whether its position is newer. Each sync keeps the position of everything started on the device, so offline playback starts in the right place. A download that starts without a slow server's answer asks alongside, as Play does on something paused.

## Open decisions

- An iPad layout too?
- Sync triage and show settings across devices later? Until then each device files what is new by itself. So with a show that goes straight to the Queue, an episode taken off on one device can come back once, when another sees it for the first time.
- Minimum ABS version: 2.26 (refresh tokens) or 2.36 (security fix)?
- App Transport Security: `NSAllowsArbitraryLoads` is on so `http://` servers work (the Connect screen warns). `NSAllowsLocalNetworking` would limit plain http to local addresses.
- Live updates and transcode readiness through the documented Socket.IO events would need a Socket.IO client (a dependency).
