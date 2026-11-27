# Cabs

An iOS client for [Audiobookshelf](https://www.audiobookshelf.org) built around a Castro-style Inbox → Queue triage model. See [docs/PLAN.md](docs/PLAN.md) and the [design canvas](https://claude.ai/artifact/9gLC6BG3tccpLHA7RWvhjU).

## Layout

| Path | What |
|---|---|
| `Cabs.xcodeproj`, `Cabs/` | iOS app target (iOS 17+). Only the `@main` entry point lives here. |
| `CabsKit/` | Swift package with everything else: API client, sign-in, models, SwiftUI screens. Builds for iOS and macOS so it can be tested without a simulator. |
| `Config/Info.plist` | Keys Xcode can't generate (App Transport Security). |
| `design/` | Claude Design canvas source. |
| `CabsUITests/` | End-to-end UI test of the iPhone app against the dev server. |
| `scripts/` | Test runner, a throwaway Audiobookshelf server, and the app icon generator (`make-icon.swift`). |

## Run

Needs Xcode 16 or newer. Open `Cabs.xcodeproj`, pick an iPhone simulator, run the **Cabs** scheme.

## Test

```bash
scripts/test.sh
```

Works with full Xcode or just the Command Line Tools. Live tests against a real server (the dev server comes with five sample books, one of them in a format the server has to convert, two podcasts and some listening progress; the audio is silence):

```bash
ACCESS_TOKEN_EXPIRY=2 scripts/dev-server.sh start
```

```bash
ABS_TEST_URL=http://localhost:13378 ABS_TEST_USERNAME=root ABS_TEST_PASSWORD=cabs-dev-password scripts/test.sh --filter LiveServer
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
