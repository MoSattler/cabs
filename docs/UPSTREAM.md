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
| Start a session, sync it, close it | API reference, "Play a Library Item or Podcast Episode", "Sync an Open Session", "Close an Open Session" |
| Offline listening sent as a session with `POST /api/session/local` | API reference, "Sync a Local Session" |
| Bookmarks | API reference, "Create a Bookmark", "Remove a Bookmark" |
| Direct-play audio from `/public/session/<session>/track/<index>` | Not in the API reference. Added to the server for players in [#4263](https://github.com/advplyr/audiobookshelf/pull/4263); the official apps use it on servers ≥ 2.22 |
| Transcoded audio from the track's `contentUrl` (an HLS playlist), played by AVPlayer as is | API reference (`contentUrl`, Stream schema); same as the official iOS app |
| Downloads from `/api/items/<item>/file/<ino>/download`, after checking `permissions.download` | Not in the API reference; the official apps use it |
| `/status` fields `app`, `serverVersion`, `authMethods`, `authFormData` | Not in the API reference; the official apps use them |

## Where documentation and server differ

Checked against Audiobookshelf 2.38.0.

1. **Sign-in.** The API reference still describes the permanent `user.token`. Access and refresh
   tokens, `/auth/refresh`, and the `x-return-tokens` / `x-refresh-token` headers are only in the
   discussion. The "OAuth2 Callback" sample shows `token` but not `accessToken` / `refreshToken`.
2. **`GET /status`.** Documented: `isInit`, `language`. Also returned: `app`, `serverVersion`,
   `authMethods`, `authFormData`.
3. **Audio track `contentUrl`.** The samples show `/s/item/<id>/<filename>`; the server returns
   `/api/items/<id>/file/<ino>`. `/public/session/<id>/track/<index>` is not documented.
4. **`PATCH /api/me/progress/<id>`.** Two undocumented rules: the server marks the item finished
   when less than 10 seconds remain (or the library's own setting), whatever `isFinished` says;
   and sending `isFinished: false` for a finished item resets `currentTime` to 0, ignoring the
   `currentTime` in the same request.
5. **`POST /api/me/sync-local-progress`** is documented ("will soon be deprecated") but no longer
   exists.
6. **`descriptionPlain`.** Samples show it on podcasts and episodes; 2.38.0 returns it only in
   expanded book metadata.
7. **File download** (`/api/items/<id>/file/<ino>/download`) is not documented.
8. **HLS transcodes and native players.** The playlist lists every segment from the start, and
   the server answers 404 for a segment it hasn't produced yet. hls.js retries; AVPlayer treats
   the 404 as a failed item. So the first attempt to play a transcoded item can fail, depending
   on whether the player or ffmpeg gets to the segment first. Cabs reports the failure and
   playing again works. The API reference offers `stream_progress` / `stream_ready` socket events
   as the way to know; Cabs has no socket connection yet.

## Proposed upstream reports

Not filed yet.

### A. Documentation (advplyr/audiobookshelf; the API docs repository has issues turned off)

> **API reference: differences found while building a third-party client (2.38.0)**
>
> I know the API reference says it's out of date and that OpenAPI docs are planned. In case it
> helps that work, these are the differences I ran into, each checked against 2.38.0:
>
> *(items 1 to 7 from the list above)*
>
> Happy to contribute any of these to the OpenAPI spec in `docs/` if that's the preferred place.

### B. Server behaviour (advplyr/audiobookshelf)

> **HLS transcode: segments return 404 until transcoded, which fails playback in AVPlayer**
>
> **What happens:** `POST /api/items/:id/play` for a file that needs transcoding returns a VOD
> playlist listing all segments. A request for a segment ffmpeg hasn't written yet gets a 404
> (`HlsRouter.streamFileRequest`). AVPlayer does not retry a 404: the `AVPlayerItem` fails with
> `CoreMediaErrorDomain -12938 (HTTP 404: File Not Found)`.
>
> **Steps:** 2.38.0 in Docker; a 60 s Opus-in-Ogg file with saved progress at 0:20; start a
> session with `supportedMimeTypes: ["audio/mpeg", "audio/mp4"]`; give `contentUrl` to AVPlayer
> and seek to 0:20 straight away. Whether it plays depends on whether the request for
> `output-3.ts` arrives before ffmpeg has written it. Under load it fails every time.
>
> **Expected:** the segment request waits for the segment (or answers `503` with `Retry-After`),
> so players that don't retry 404s can play transcodes without the socket connection.
