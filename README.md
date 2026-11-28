# Cabs

An iOS client for [Audiobookshelf](https://www.audiobookshelf.org) built around a Castro-style Inbox → Queue triage model. See [docs/PLAN.md](docs/PLAN.md), [docs/UPSTREAM.md](docs/UPSTREAM.md) (how Cabs follows the official docs, and where they differ from the server) and the [design canvas](https://claude.ai/artifact/9gLC6BG3tccpLHA7RWvhjU).

## Layout

| Path | What |
|---|---|
| `Cabs.xcodeproj`, `Cabs/` | iOS app target (iOS 17+). Only the `@main` entry point lives here. |
| `CabsKit/` | Swift package with everything else: API client, sign-in, models, SwiftUI screens. Builds for iOS and macOS so it can be tested without a simulator. |
| `Config/` | `Info.plist` (keys Xcode can't generate: App Transport Security), `Version.xcconfig` (the app's version, which release-please sets) and `ExportOptions.plist` (how a release is signed and uploaded). |
| `.github/workflows/release.yml`, `release-please-config.json` | Releases: see [Release](#release). |
| `design/` | Claude Design canvas source. |
| `docs/` | The plan and upstream notes, and the website (`index.html`), for GitHub Pages to publish from `main` as it is. Preview it with `python3 -m http.server 4001 --directory docs`. |
| `CabsUITests/` | End-to-end UI test of the iPhone app against the dev server. |
| `scripts/` | A throwaway Audiobookshelf server for tests, the app icon generator (`make-icon.swift`) and the App Review submission (`submit-for-review.swift`). |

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

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org). `feat:` and `fix:` commits make a release, and their subjects become the changelog and the App Store's What's New, so write them for the people who use Cabs. `docs:`, `test:`, `refactor:`, `chore:` and `ci:` don't make a release.

[release-please](https://github.com/googleapis/release-please) keeps a release PR open with the next version and its changelog. Merging it sets `Config/Version.xcconfig`, updates `CHANGELOG.md`, tags the version and publishes a GitHub release. Then [`release.yml`](.github/workflows/release.yml) builds that version, signs it with Apple's cloud-managed distribution certificate, uploads it to App Store Connect and runs `scripts/submit-for-review.swift`. That sets What's New and submits the version for review, and Apple releases it once it's approved. If a step fails, fix the cause and re-run the failed job.

Setup, once:

1. In App Store Connect › Users and Access › Integrations › App Store Connect API, generate a team key with the Admin role (cloud signing needs it) and download it.
2. In the repository's Settings › Environments, create an environment named `app-store`. Limit its deployment branches to `main` and add yourself as a required reviewer. Then add its secrets: `ASC_KEY_ID` (the key's ID), `ASC_ISSUER_ID` (the issuer ID above the list of keys) and `ASC_KEY` (the contents of the downloaded `.p8` file). As environment secrets, only that job can read them, and only after your approval.
3. In Settings › Actions › General, allow GitHub Actions to create pull requests, so release-please can open its PR.
