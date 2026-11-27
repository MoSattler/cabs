# Cabs — plan

An iOS client for [Audiobookshelf](https://www.audiobookshelf.org) (ABS) built around Castro's listening model: new things land in an **Inbox**, you triage them into a **Queue**, and the Queue is the only thing that plays next. Same model for audiobooks and podcast episodes.

Design: [Claude Design canvas](https://claude.ai/artifact/9gLC6BG3tccpLHA7RWvhjU) · source in [`design/project/`](../design/project).

We borrow Castro's interaction model, not its brand: own name, icon, colours and type.

## Concepts

| Castro idea | Cabs | Backed by in ABS |
|---|---|---|
| Inbox | New podcast episodes + books newly added to a library | `recent-episodes`, library items sorted by `addedAt` |
| Queue | One ordered list of books and episodes | Local only (v1). ABS playlists belong to one library, so one playlist can't hold books and episodes together |
| Archive | Hidden from Inbox; still in Library | Local only (v1) |
| Subscription settings | Per show: new episodes go to Inbox / Queue / Archive, speed, skip intro | Local only (v1) |
| Played | Finished | `mediaProgress.isFinished` |
| Tap row to expand actions | Same: Play · Up next · Queue last · Archive | — |

## Screens (in the design)

1. **Queue** — up next list, drag to reorder, mini player, tab bar.
2. **Inbox** — tap a row to expand triage actions; Undo toast; Archive all; empty state. (Clickable in the canvas.)
3. **Library** — library switcher (each ABS library), Continue listening shelf, cover grid; podcast tiles show new-episode counts.
4. **Player** — chapter-relative scrubber with whole-book progress, ±15/30 s, chapter skip, speed, sleep timer (incl. end of chapter), chapters sheet, bookmark.
5. **Book detail** — resume / up next / download, chapter list with played state.
6. **Podcast detail** — per-show routing (Inbox / Queue / Archive), speed, skip intro, episode list with status.
7. **Connect** — server URL check, username + password, SSO.

Not drawn yet: Search, Settings, Downloads, Sleep-timer sheet, CarPlay.

## Stack

- **SwiftUI, iOS 17+**, Swift concurrency, `@Observable` models.
- **AVFoundation** for playback; **MediaPlayer** for lock screen / Control Center / remote commands; **AVAudioSession** `.spokenAudio`.
- **JSON files in Application Support** for local state, one per account (the queue now; inbox triage and show settings next). Small ordered lists don't need a database.
- **URLSession** (async/await; background session for downloads). No third-party networking.
- **Keychain** for tokens.

## ABS API surface

Auth (ABS ≥ 2.26 issues short-lived access tokens + rotating refresh tokens; target ≥ 2.36, which fixes CVE-2026-73085):

- `POST /login` → user + tokens · `POST /auth/refresh` · `POST /api/authorize` on launch
- SSO: OAuth2 + PKCE via `ASWebAuthenticationSession`, redirect `cabs://oauth`. Server admins must add that URI to *Allowed Mobile Redirect URIs*.
- Refresh on 401, once, then retry; serialize refreshes (single in-flight task) because tokens rotate.

Browse:

- `GET /api/libraries` · `GET /api/libraries/:id/items` (paged, sort, filter) · `GET /api/libraries/:id/personalized` (shelves)
- `GET /api/libraries/:id/recent-episodes` · `GET /api/items/:id?expanded=1` · `GET /api/items/:id/cover`

Playback & progress:

- `POST /api/items/:id/play[/:episodeId]` → playback session (tracks, chapters, start time)
- `POST /api/session/:id/sync` every ~15 s and on pause · `POST /api/session/:id/close`
- Offline: `POST /api/session/local-all` to upload sessions recorded without network
- `PATCH /api/me/progress/:id[/:episodeId]` for mark finished / reset · `POST /api/me/item/:id/bookmark`

Live updates: Socket.IO (`user_item_progress_updated`, `item_added`, …) — later; poll on foreground first.

## Architecture

```
App (SwiftUI)
├─ Features/  Queue · Inbox · Library · Detail · Player · Connect
├─ Player/    PlaybackEngine (AVQueuePlayer over a session's tracks)
│             NowPlaying (MPNowPlayingInfoCenter + MPRemoteCommandCenter)
│             ProgressReporter (session sync + offline buffer)
├─ Queue/     QueueStore (ordered list, stored per account)
│             InboxStore (new-item detection + triage state)
├─ ABS/       APIClient (typed endpoints, auth refresh) · Models (Codable)
└─ Storage/   SwiftData models · Keychain · DownloadManager
```

Rules that keep it simple:

- **One source of truth per fact.** Progress, finished state and bookmarks live on the server; queue, triage and show settings live on the device.
- **The engine plays whatever is at the top of the Queue.** Play-from-anywhere = "move to top, then play".
- **Book time is global.** A multi-file book maps global time ⇄ (track, offset) in one place; chapters and the scrubber use global time.

## Inbox rules

- "New" = a book or episode whose `addedAt` (server time) is after the **watermark**: the newest `addedAt` seen at the last check. The first check only sets it, so the Inbox starts empty instead of holding the whole library, and server time avoids clock skew. Each check looks at the newest 50 per library.
- An item leaves the Inbox when it is queued, archived, started, or finished anywhere.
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
| M6 ✅ | Search, Settings (skip lengths, default speed, remove finished downloads), Dynamic Type | Search finds books, series, authors, podcasts and episodes on a real server |
| M7 | CarPlay (needs Apple's CarPlay audio entitlement), widgets, background inbox refresh | Needs Xcode: new targets |

## Risks to spike early (in M0/M2)

- **Multi-file books:** handled in M2 with `AVQueuePlayer`, one item per file; crossing and seeking across files is covered by a live test. Gapless hand-off still needs a listen on a device.
- **Formats AVPlayer can't play** (Ogg, Opus in Ogg, WMA) need the server's HLS transcode, which needs authenticated segment requests. M2 shows an error for these.
- **Token rotation:** concurrent requests racing a refresh, and recovering after the app was suspended mid-refresh.
- **Self-hosted networking:** plain-HTTP LAN servers (ATS `NSAllowsLocalNetworking`), self-signed certs, reverse-proxy subpaths (`/audiobookshelf`).

- **Downloads finishing in the background:** iOS relaunches the app to hand over finished background downloads, but the download session is created with the tab view. Check on a device that downloads finish while the app is suspended; if not, create the session at launch.
- **Offline listening time:** offline positions reach the server, but the seconds listened offline don't count towards the server's listening stats (that needs `POST /api/session/local`).

## Open decisions

- iOS only, or also iPadOS/macOS (Catalyst) from the start?
- Sync queue, triage and show settings across devices later? (Per-library ABS playlists can mirror the queue only partly.)
- Minimum ABS version: 2.26 (refresh tokens) or 2.36 (security fix)?
