# Following the book

Cabs uses Audiobookshelf's and Apple's interfaces the way their documentation describes, with no
workarounds. Where the documentation and the server disagree, the difference is written down
here and reported upstream instead of being patched over in the app.

## What "the book" is for Audiobookshelf

| Source | Covers | State |
|---|---|---|
| [API reference](https://api.audiobookshelf.org) ([source](https://github.com/audiobookshelf/audiobookshelf-api-docs)) | Most endpoints | Its introduction says it is out of date and no longer maintained. Last changed July 2025. |
| [New JWT authentication](https://github.com/advplyr/audiobookshelf/discussions/4460) | Sign-in, token refresh, sign-out for third-party apps | Current. The website's API-keys page points here. |
| [OIDC docs](https://www.audiobookshelf.org/docs/documentation/server-management/oidc-authentication) | SSO setup, mobile redirect URIs | Current |
| [OpenAPI spec](https://github.com/advplyr/audiobookshelf/tree/master/docs) | 31 paths (authors, libraries, podcasts, series, notifications, email) | In progress; nothing on sign-in, playback, sessions or progress yet |
| [Official app source](https://github.com/advplyr/audiobookshelf-app) | How the maintainer's own client does it | Reference where the documents are silent |

## How each thing Cabs does is backed

| Cabs does | Backed by |
|---|---|
| Sign in with `x-return-tokens`, refresh on 401 with `x-refresh-token`, sign out | JWT discussion |
| SSO: `/auth/openid` with PKCE, cookies kept, provider page in a browser, `/auth/openid/callback` | API reference, "OAuth2 Authorization Request" and "OAuth2 Callback" |
| Libraries, items, personalized shelves, recent episodes, search, item detail, covers (`width` only) | API reference |
| Start a session, sync it, close it; closed without sync data when the server has heard everything, so it keeps the position it has | API reference, "Play a Library Item or Podcast Episode", "Sync an Open Session", "Close an Open Session" (the sync data is optional) |
| Notice that the session of a stream is gone, and open a new one: 404 from `/api/session/<session>`, asked with HEAD, as the answer to GET holds the whole podcast | API reference, "Get an Open Session". The server forgets its sessions when it restarts and drops one that wasn't used for 36 hours; a note in its code (`CronManager.js`) asks clients to open a closed one again |
| Notice that what is paused here was listened to elsewhere: its progress, asked for on Play and on each refresh | API reference, "Get a Media Progress"; the official apps ask on Play too |
| Offline listening sent as a session with `POST /api/session/local` | API reference, "Sync a Local Session" |
| Take a started item off the Queue everywhere, and put it back: `remove-from-continue-listening`, and `hideFromContinueListening` in `PATCH /api/me/progress/<item>` | API reference, "Remove an Item From Continue Listening", "Create/Update Media Progress" |
| The same Queue on every device of an account: a playlist in each library, with the places of its entries in the description | API reference, "Get a Library's User Playlists", "Get a Playlist", "Create a Playlist", "Add an Item to a Playlist", "Remove an Item From a Playlist", "Update a Playlist" |
| Bookmarks | API reference, "Create a Bookmark", "Remove a Bookmark" |
| Unsubscribe: `DELETE /api/items/<item>`, with `hard=1` to delete the files too, after checking `permissions.delete` | API reference, "Delete a Library Item" |
| Notice a book or episode removed from the server: 404 from `GET /api/items/<item>` or `GET /api/podcasts/<item>/episode/<episode>` | API reference, "Get a Library Item", "Get a Podcast Episode" |
| Direct-play audio from `/public/session/<session>/track/<index>` | Not in the API reference. Added to the server for players in [#4263](https://github.com/advplyr/audiobookshelf/pull/4263); the official apps use it on servers ≥ 2.22 |
| Transcoded audio from the track's `contentUrl` (an HLS playlist), played by AVPlayer as is | API reference (`contentUrl`, Stream schema); same as the official iOS app |
| Downloads from `/api/items/<item>/file/<ino>/download`, after checking `permissions.download` | Not in the API reference; the official apps use it |
| `/status` fields `app`, `serverVersion`, `authMethods`, `authFormData` | Not in the API reference; the official apps use them |

## Where documentation and server differ

Checked against Audiobookshelf 2.38.0.

1. **Sign-in.** The API reference describes only the permanent `user.token`. That token is still
   returned and still accepted, so the reference is incomplete rather than wrong: access and
   refresh tokens, `/auth/refresh`, and the `x-return-tokens` / `x-refresh-token` headers are
   only in the discussion. The "OAuth2 Callback" sample shows `token` but not `accessToken` /
   `refreshToken`.
2. **`GET /status`.** Documented: `isInit`, `language`. Also returned: `app`, `serverVersion`,
   `authMethods`, `authFormData`.
3. **Audio track `contentUrl`.** The samples show `/s/item/<id>/<filename>`; the server returns
   `/api/items/<id>/file/<ino>`. `/public/session/<id>/track/<index>` is not documented.
4. **`PATCH /api/me/progress/<id>`** (`MediaProgress.applyProgressUpdate`). Three things the
   reference doesn't say:
   - The server marks the item finished when less than 10 seconds remain (or
     `markAsFinishedTimeRemaining` / `markAsFinishedPercentComplete`, also undocumented),
     whatever `isFinished` says.
   - `isFinished: false` for a finished item resets `currentTime` to 0 and drops the
     `currentTime` sent in the same request. Deliberate in the code.
   - When the request contains `isFinished` at all, its `progress` is not stored: `currentTime`
     changes and `progress` keeps its old value. This one looks like a server slip, not a
     documentation gap.
5. **`POST /api/me/sync-local-progress`** is documented ("will soon be deprecated") but no longer
   exists (404).
6. **`descriptionPlain`** is returned in expanded book metadata; the reference's book schema
   doesn't list it. (It lists it only for podcast feed lookups.)
7. **File download** (`/api/items/<id>/file/<ino>/download`) is not documented.
8. **HLS transcodes and native players.** The playlist is complete from the first moment (VOD,
   every segment listed, `#EXT-X-ENDLIST`), and the server answers 404 for a segment ffmpeg
   hasn't written yet. The web client is built for that: it tells hls.js to retry segment 404s
   (`LocalAudioPlayer.js`, 8 retries). AVPlayer isn't: it notes the 404, tries the following
   segments, and the item fails with `NSURLErrorDomain -1100`. Once it is more than 10 segments
   ahead of ffmpeg the server takes that for a seek and restarts the transcode there
   (`Stream.checkSegmentNumberRequest`), so the segments at the playback position never come.

   Whether it fails depends on how long the first segment takes. Measured with curl and a bare
   AVPlayer (no Cabs code), 2.38.0 in Docker:

   | File | Resume at | 404s before the first segment | AVPlayer |
   |---|---|---|---|
   | 40 min WMA | 10:00 | about 50 ms | played 21 of 21 |
   | 3 h Opus | 10:00 | about 80 ms | played 3 of 5 |
   | 3 h Opus | 1:00:00 | about 2.6 s | failed 10 of 10 |

   Cabs reports the failure; playing again works once the segment exists.
9. **`GET /api/libraries/<id>/episode-downloads`** is documented as the download in progress
   and the queue. The server answers it from its response cache (`ApiCacheManager`, mounted on
   every `GET /api/libraries/…`), which is cleared only when the database changes. Asking for a
   download (`POST /api/podcasts/<id>/download-episodes`), starting it or failing it doesn't
   change the database, so for as long as the download runs the answer can be the one from
   before it began: nothing downloading. Measured on 2.38.0 in Docker: an 8 second download,
   polled every second, was never listed. The episode being added clears the cache, so the
   list catches up once a download succeeds, never when one fails.

   Cabs therefore takes an episode's absence from the list as no sign the server is done. What
   it asked for counts as failed only once the list has shown it and then lost it without the
   episode arriving, or after 10 minutes without it arriving ("Your server hasn't fetched this
   episode yet."). Reported as [#5802](https://github.com/advplyr/audiobookshelf/issues/5802). Up to 1.5.0 it read the stale list as "done": the episode was reported as
   failed, and when it arrived it went to the Inbox instead of the Queue.
10. **`PATCH /api/playlists/<id>`** (`PlaylistController.update`). The reference calls `items` "the
   items in the playlist". They only set the order:
   - With more or fewer entries than the playlist has, the server answers 400. By then it has
     saved the new `description`.
   - With a wrong entry among them it answers 200, and the one that is missing goes to the top.

   So Cabs adds and removes entries one by one, sets the order last, and looks at the answer. It
   doesn't use `batch/add` and `batch/remove`: in the code, the first runs into an error it doesn't
   catch when an episode is gone, and the second leaves gaps in the server's own numbering, so what
   is added later can end up in the wrong place.

## Why Cabs has the server convert Ogg and Opus

Current iOS and macOS can play Ogg (Opus, Vorbis): AVFoundation lists `audio/ogg` as playable,
and the official iOS app asks for these files as they are
([audiobookshelf-app#553](https://github.com/advplyr/audiobookshelf-app/issues/553)). Cabs
doesn't, because AVPlayer can't keep exact time in an Ogg file it is streaming. Measured on
macOS 26 with a bare AVPlayer and a 1 hour Opus file that changes tone every 5 minutes:

| Asset option | Length reported | Seeks | Until audio starts at 250 KB/s (20 MB file) |
|---|---|---|---|
| Default | 1:11:51 to 1:22:01 | Wrong place: 50 seconds and more off late in the file | Under 1 s |
| `AVURLAssetPreferPreciseDurationAndTimingKey` | 1:00:00 | Exact | 85 s: the whole file is downloaded first |

Resume positions, chapters and bookmarks need exact time. So Cabs leaves `audio/ogg` out of
`supportedMimeTypes` and the server converts those files; its HLS stream has exact time. That is
why the list in `Playback.swift` is written by hand and not taken from
`AVURLAsset.audiovisualMIMETypes()`.

Open: a downloaded Ogg file could be played exactly with the precise-timing option, since
reading a local file is quick. Cabs doesn't offer Ogg downloads yet.

## Where SwiftUI's `Slider` differs from its documentation

`Slider(value:in:onEditingChanged:)` says `onEditingChanged` is called when editing begins and
ends. On iOS 27.2 (iPhone and simulator) a quick flick sometimes gets no call that it ended, and
from then on the slider calls it neither for the start nor for the end of later drags; their values
still arrive through the binding. Seen 2026-11-30 on an iPhone (screen recordings with the
diagnostic log: two flicks to the right sent nothing) and reproduced in the iPhone 18 Pro
simulator: one start logged, then three drags with no end and no new start. Cabs' scrubber waited
for the end before seeking, so it showed the place dragged to while the audio played on.

Cabs no longer waits for it: every value is a seek, one at a time (`Scrubbing`).

## Where `AVPlayer` leaves a seek unanswered

The completion handler of `seek(to:toleranceBefore:toleranceAfter:)` is documented as called when
the seek is done, or interrupted by another one or any other operation. It isn't when the audio
doesn't come. Measured on macOS 26.6.2 on 2026-12-27, with missing files and with a server of our
own:

| The audio | The handler |
|---|---|
| The first a new player gets, and it fails | Called at once, before it has failed |
| Any other that fails | Never called, not even once the player has moved on to something else |
| The server takes the request and sends nothing | Never called; the item still says `.unknown` after 100 s |
| Either of these, after `AVPlayerItem.cancelPendingSeeks()` | Called at once, with `finished` false |

Until the seek is done, `currentTime()` can be 0. Cabs waited for the handler before anything else
could play, and took that 0 for the place. So once something had been played, one stream without
audio was enough: nothing played any more, and its place went back to the beginning, on the server
too.

Now Play doesn't wait for it, AVPlayer's time is the place only once the seek is done, and a file
that fails or is taken off has its seeks cancelled.

## Where `AVPlayer` gives up on a stream

An address that answers 404 from the start fails at once (`NSURLErrorDomain -1100`). One that did
send audio and then doesn't any more never fails. Measured with a bare AVPlayer on macOS 26.6.2 on
2026-12-27, with MP3s sent at 1.5 to 10 times the speed they play at, whose connection was cut after
a few seconds:

| From then on the address | AVPlayer, once it has played what it had |
|---|---|
| Answers 404 | Has asked up to ten times. Waits (`.waitingToPlayAtSpecifiedRate`) without an error, and doesn't ask again, not after `pause()` and `play()` either |
| Can't be reached for 12 to 30 s, then sends audio | Asks again about 30 s after the cut, and plays on |
| Can't be reached for 50 s, then sends audio | Has asked once, after those 30 s. Waits for good, like after a 404 |

Moved during that time to a place it hadn't fetched, it either waits, and asks again after 30 s, or
says that it plays (`.playing`) while its clock runs on without a sound, at about three quarters of
the speed. Then it asks every half second, so the audio is there soon after the server is, but
starts wherever the clock is by then: after 60 s without a connection, 45 s of a book were left out.
If the clock gets to the end of the file, and about 1.5 s past it, AVPlayer says that it has played
the file to its end (`didPlayToEndTimeNotification`) and goes on with the next. All that time
`AVPlayerItem.isPlaybackBufferEmpty` is true. It never was in about 1,900 checks while there was
sound, with files on the device, streams and a converted one, but it was at 6 of 177 real ends, where
the last of the audio had come just in time. A WAV that comes more slowly than it plays also runs on
without a sound, and nothing says so.

If the address refuses (404, 503) or can't be reached for only a second or two, just as AVPlayer asks
for a place it hasn't fetched, AVPlayer mostly goes on within 5 s. Now and then it has given up all
the same: in 2 of 360 moves, and with 7 of 32 MP3s and FLACs that were refused while it opened them
at a place inside. Then it waits without an error, for all of the 50 s measured, while the address
answers everyone else. Sent to the same place again, it asks for nothing.

`AVPlayerItem.loadedTimeRanges` tells this from an address that is slow. As long as anything came
after a move in an opened file, at 4 to 60 kB/s, it changed from every half second to the next. With
an address that took 8 s to begin, it stood still for 8.5 s at most. While AVPlayer opens a file it's
empty, for up to 28 s with an M4B of an hour. The access log is of no use there: it says 0 bytes all
that time. Audio that comes too late, because the clock has run on past it, doesn't show in the
ranges. But AVPlayer can't play it any more either.

So a stream never played again after a restart of the server or a minute without a connection, and
said nothing. Now playing with an empty buffer counts as waiting: the place stands still, and if
AVPlayer gets to the end of the file like that, with more than half a second left after the place, it
isn't the end. The server is asked about the session for as long as a stream has no audio. When it
answers after it didn't, the audio is fetched again from the same place, in a new session if the old
one is gone. When it answers all along, that happens once nothing more of an opened file has come for
eleven answers in a row. That takes about 36 s, so AVPlayer's own second attempt comes first.

## Proposed upstream reports

Not filed, except D. Each claim was checked three ways: against a running 2.38.0, against the server source
at tag `v2.38.0`, and against the full source of the API reference. No existing report of any
was found in `advplyr/audiobookshelf` or `advplyr/audiobookshelf-app`.

| Report | Verdict |
|---|---|
| A. Documentation | The differences are real, but they are gaps in a reference that says itself it is out of date. Not bugs, and of little use as an issue. The exception is the third point of item 4, which is server behaviour and can be reported alone. |
| B. HLS 404 | Real, and reproducible without Cabs. Intended for hls.js, which retries; it breaks players that use the platform's HLS support whenever the first segment is slow. |
| D. Download list cached | Real, and reproducible with curl. Item 9. Also affects the web app's Download Queue page. Not fixed on `master` (2026-12-03). Filed as [#5802](https://github.com/advplyr/audiobookshelf/issues/5802) on 2026-12-03, fix proposed in [#5803](https://github.com/advplyr/audiobookshelf/pull/5803). The closest earlier report, [#5787](https://github.com/advplyr/audiobookshelf/issues/5787) (fixed by #5788), is a different cache race: a response cached while the cache was being cleared. Here nothing clears it. |

### A. Documentation (advplyr/audiobookshelf; the API docs repository has issues turned off)

> **API reference: differences found while building a third-party client (2.38.0)**
>
> I know the API reference says it's out of date and that OpenAPI docs are planned. In case it
> helps that work, these are the differences I ran into, each checked against 2.38.0:
>
> *(items 1 to 7 from the list above)*
>
> Happy to contribute any of these to the OpenAPI spec in `docs/` if that's the preferred place.

### A2. Server behaviour (advplyr/audiobookshelf)

> **`PATCH /api/me/progress/:id` ignores `progress` when the request also has `isFinished`**
>
> **Steps:** 2.38.0. An unfinished item at `currentTime` 60, `progress` 0.44. Send
> `{"currentTime": 90, "progress": 0.67, "isFinished": false}`.
>
> **Result:** `currentTime` is 90, `progress` is still 0.44. The same request without
> `isFinished` stores 0.67.
>
> **Cause:** in `MediaProgress.applyProgressUpdate` the branch that stores `progress` is the
> `else` of `if (progressPayload.isFinished !== undefined)`.
>
> **Expected:** `progress` is stored, as it is when `isFinished` is left out.

### B. Server behaviour (advplyr/audiobookshelf)

> **HLS transcode: a segment that isn't ready answers 404, which fails playback in AVPlayer**
>
> **What happens:** `POST /api/items/:id/play` for a file that needs transcoding returns a
> playlist that is complete straight away (`#EXT-X-PLAYLIST-TYPE:VOD`, every segment,
> `#EXT-X-ENDLIST`). Until ffmpeg has written a segment, `HlsRouter.streamFileRequest` answers
> 404 for it. The web client handles that by retrying segment 404s in hls.js
> (`LocalAudioPlayer.js`). AVPlayer doesn't retry: it logs `-12938` (HTTP 404) for the segment
> and requests the next ones. When it is more than 10 segments ahead,
> `Stream.checkSegmentNumberRequest` treats it as a seek and restarts the transcode there. The
> item ends with `NSURLErrorDomain -1100`.
>
> **Steps:** 2.38.0 in Docker. A 3 hour Opus file with saved progress at 1:00:00. Start a session
> with `forceTranscode` and give `contentUrl` to an `AVPlayer` (or `AVQueuePlayer`, as the iOS app
> does), seek to 1:00:00, play.
>
> **Result:** fails 10 times of 10. With curl, `output-600.ts` answers 404 for about 2.6 seconds
> before the first 200. The same file resumed at 10:00 (404 for about 80 ms) played 3 times of 5;
> a 40 minute WMA file (about 50 ms) played every time. So it depends on how long ffmpeg needs
> for the first segment.
>
> **Affects:** the iOS app when it falls back to transcoding, and third-party apps that use the
> platform's HLS player.
>
> **Suggestion:** have the segment request wait (up to a limit) until the segment has been
> written, so players that don't retry 404s can play transcodes.

### C. Apple Feedback (SwiftUI, iOS 27.2)

Not filed. Seen only in Cabs' player (a `Slider` in a sheet, its value bound to state that
playback updates twice a second); not yet reduced to a small project.

> **Slider stops calling onEditingChanged after a quick flick**
>
> **Steps:** a `Slider(value:in:onEditingChanged:)` in a sheet. Drag the thumb and let go
> while still moving, so it glides on; then drag again right away.
>
> **Result:** the first drag gets `onEditingChanged(true)` but never `false`. Later drags get
> neither, though their values still reach the binding.
>
> **Expected:** each drag begins with `true` and ends with `false`, as documented.

### D. Server behaviour (advplyr/audiobookshelf)

Filed as [#5802](https://github.com/advplyr/audiobookshelf/issues/5802) on 2026-12-03, fixed by [#5803](https://github.com/advplyr/audiobookshelf/pull/5803) (not yet merged), with the control run and the web app's Download Queue page added. The draft below is what it grew from.

> **`GET /api/libraries/:id/episode-downloads` is served from the API cache, so it misses downloads in progress**
>
> **Steps:** 2.38.0 in Docker. Call `GET /api/libraries/<podcast library>/episode-downloads`
> (`{"queue":[]}`). Then `POST /api/podcasts/<podcast>/download-episodes` with an episode from
> its feed that takes a few seconds to download, and call the first request again every second.
>
> **Result:** `{"queue":[]}` for the whole download; `currentDownload` never appears. The
> response is current again only after the episode has been added. Asked at the same moments,
> a URL the cache hasn't seen (the same path with any query string) does list the download.
>
> **Affects:** the web app's Download Queue page (`pages/library/_library/podcast/download-queue.vue`)
> reads this endpoint when it opens and relies on socket events after that. Opened once while
> idle, then again during a download, it shows nothing downloading. Third-party clients that
> poll the endpoint never see downloads in progress.
>
> **Cause:** `ApiRouter` puts `apiCacheManager.middleware` on every `GET /^\/libraries/`, and
> `ApiCacheManager` clears its entries on database hooks. The download queue lives in
> `PodcastManager` memory; queueing, starting or failing a download writes nothing to the
> database, so the cached answer stays.
>
> **Expected:** the endpoint reflects `PodcastManager.getDownloadQueueDetails` at the time of
> the request, e.g. by leaving `/libraries/:id/episode-downloads` out of the cache.
