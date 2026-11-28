# Cabs

An iOS client for [Audiobookshelf](https://www.audiobookshelf.org) built around a Castro-style Inbox → Queue triage model. See [docs/PLAN.md](docs/PLAN.md), [docs/UPSTREAM.md](docs/UPSTREAM.md) (how Cabs follows the official docs, and where they differ from the server) and the [design canvas](https://claude.ai/artifact/9gLC6BG3tccpLHA7RWvhjU).

## Layout

| Path | What |
|---|---|
| `Cabs.xcodeproj`, `Cabs/` | iOS app target (iOS 17+). Only the `@main` entry point lives here. |
| `CabsKit/` | Swift package with everything else: API client, sign-in, models, SwiftUI screens. Builds for iOS and macOS so it can be tested without a simulator. |
| `Config/` | `Info.plist` (keys Xcode can't generate: App Transport Security) and `Version.xcconfig` (the app's version, which release-please sets). |
| `.github/workflows/release.yml`, `release-please-config.json` | Versions and GitHub releases: see [Release](#release). |
| `design/` | Claude Design canvas source. |
| `docs/` | The plan and upstream notes, and the website (`index.html`), for GitHub Pages to publish from `main` as it is. Preview it with `python3 -m http.server 4001 --directory docs`. |
| `CabsUITests/` | End-to-end UI test of the iPhone app against the dev server. |
| `scripts/` | A throwaway Audiobookshelf server for tests, and the app icon generator (`make-icon.swift`). |

## Run

Needs Xcode 16 or newer. Open `Cabs.xcodeproj`, pick an iPhone simulator, run the **Cabs** scheme.

## Test

```bash
swift test --package-path CabsKit
```

Live tests against a real server (the dev server comes with five sample books, one of them in a format the server has to convert, two podcasts and some listening progress; the audio is silence):

```bash
ACCESS_TOKEN_EXPIRY=2 scripts/dev-server.sh start
```

```bash
ABS_TEST_URL=http://localhost:13378 ABS_TEST_USERNAME=root ABS_TEST_PASSWORD=cabs-dev-password swift test --package-path CabsKit
```

`SSO=1` also starts a stand-in OpenID Connect provider and turns on SSO, so the SSO test runs too:

```bash
SSO=1 ACCESS_TOKEN_EXPIRY=2 scripts/dev-server.sh start
```

```bash
scripts/dev-server.sh stop
```

SSO on a real server: an admin adds `cabs://oauth` under Settings › Authentication › Allowed Mobile Redirect URIs.

On the iPhone simulator: the end-to-end UI test (`CabsUITests`) and the package tests, against the dev server:

```bash
TEST_RUNNER_ABS_TEST_URL=http://localhost:13378 TEST_RUNNER_ABS_TEST_USERNAME=root TEST_RUNNER_ABS_TEST_PASSWORD=cabs-dev-password xcodebuild test -project Cabs.xcodeproj -scheme Cabs -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

## Release

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org). `feat:` and `fix:` commits make a release and go into its notes, so write their subjects for the people who use Cabs. `docs:`, `test:`, `refactor:`, `chore:` and `ci:` don't make a release.

[release-please](https://github.com/googleapis/release-please) keeps a release PR open with the next version and its notes: a `feat:` raises the minor version, a `fix:` the patch. Merging it sets the version in `Config/Version.xcconfig`, adds the notes to `CHANGELOG.md`, tags the version and publishes a GitHub release with them.

Building and uploading are still done by hand. The build number (`CURRENT_PROJECT_VERSION` in the project) isn't part of this: when you distribute a build, Xcode raises it if that version already has a build with the same number.
