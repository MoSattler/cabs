# Contributing to Cabs

Cabs is a SwiftUI app for iOS 17 and newer, with a Mac version (macOS 14 and newer) in the making. The plan is in [docs/PLAN.md](docs/PLAN.md), how Cabs follows the official Audiobookshelf docs (and where they differ from the server) in [docs/UPSTREAM.md](docs/UPSTREAM.md), and the design in the [design canvas](https://claude.ai/artifact/9gLC6BG3tccpLHA7RWvhjU).

## Layout

| Path | What |
|---|---|
| `Cabs.xcodeproj`, `Cabs/` | App target for iOS and macOS. Only the `@main` entry point lives here. |
| `CabsKit/` | Swift package with everything else: API client, sign-in, models, SwiftUI screens. Builds for iOS and macOS, so it can be tested without a simulator. |
| `Config/` | `Info.plist` (keys Xcode can't generate: App Transport Security), `Cabs-macOS.entitlements` (the Mac app's sandbox), `Version.xcconfig` (the app's version, which release-please sets) and `ExportOptions.plist` and `ExportOptions-macOS.plist` (how a release is signed and uploaded). |
| `.github/workflows/release.yml`, `release-please-config.json` | Releases: see [Release](#release). |
| `design/` | Claude Design canvas source. |
| `docs/` | The plan and upstream notes, and the website (`index.html`), for GitHub Pages to publish from `main` as it is. Preview it with `python3 -m http.server 4001 --directory docs`. |
| `CabsUITests/` | End-to-end UI test of the iPhone app against the dev server. |
| `scripts/` | A throwaway Audiobookshelf server for tests, one with the website's sample library (`screenshot-server.py`), and the app icon generator (`make-icon.swift`). |

## Run

Needs Xcode 16 or newer. Open `Cabs.xcodeproj`, pick an iPhone simulator or My Mac, run the **Cabs** scheme.

On a Mac that has Cabs installed, give the Mac build another bundle identifier, or the two share their data:

```bash
xcodebuild build -project Cabs.xcodeproj -scheme Cabs -destination 'platform=macOS' -derivedDataPath .build PRODUCT_BUNDLE_IDENTIFIER=com.mosattler.cabs.dev
```

```bash
open .build/Build/Products/Debug/Cabs.app
```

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

## Logs

Cabs writes to Apple's unified log on the device, subsystem `com.mosattler.cabs`, categories `network`, `playback` and `downloads`: every request to the server (method, path, status, time), token renewals and sign-outs, what is played and from where, and why playback, a download or sending listening failed. Nothing is sent anywhere, and there is nothing to switch on. Tokens, the server's address, titles and search terms are never written, nor a playback session's id (the key to its audio).

Failures, refusals, playback starts and token renewals stay on disk until iOS trims them. Successful requests are info messages, kept in memory only for a while, so collect the log soon after a problem.

In the app: Settings › Share diagnostic log sends a text file of what Cabs logged since it last started, by Mail, Messages, AirDrop or to Files. Anything older is only in a sysdiagnose.

Live, with the iPhone connected to the Mac: open Console on the Mac, pick the iPhone, turn on Action › Include Info Messages, and search for `subsystem:com.mosattler.cabs`.

Afterwards, from the Mac, take a sysdiagnose of the iPhone (a few minutes) and read Cabs' part of it:

```bash
xcrun devicectl device sysdiagnose --device "<iPhone name>" --destination ~/Desktop/sysdiagnose
```

```bash
log show --info --predicate 'subsystem == "com.mosattler.cabs"' ~/Desktop/sysdiagnose/<unpacked folder>/system_logs.logarchive
```

Without a Mac at hand: press both volume buttons and the side button for a second, wait about ten minutes, then share it from Settings › Privacy & Security › Analytics & Improvements › Analytics Data › `sysdiagnose_…`.

## Pull requests

Every PR shows screenshots before (`main`) and after (the branch), side by side: same screen, same data. The [template](.github/pull_request_template.md) has the table. If nothing visible changes, the PR says "No visible change".

Take them in the iPhone simulator with the dev server's sample data (`xcrun simctl io booted screenshot after.png`). The images go on the `pr-screenshots` branch, which is never merged, so they stay out of `main`:

```bash
git fetch origin pr-screenshots && git worktree add /tmp/pr-screenshots pr-screenshots
```

(The first time, when the branch doesn't exist yet: `git worktree add --orphan -b pr-screenshots /tmp/pr-screenshots`.) Copy the images to `/tmp/pr-screenshots/<branch>/`, then:

```bash
git -C /tmp/pr-screenshots add -A && git -C /tmp/pr-screenshots commit -m "Screenshots" && git -C /tmp/pr-screenshots push -u origin pr-screenshots && git worktree remove /tmp/pr-screenshots
```

They show at `https://raw.githubusercontent.com/MoSattler/cabs/pr-screenshots/<branch>/<file>`.

## Website screenshots

The website and the README show the screens in `docs/screenshots`, taken with a richer sample library than the dev server's: public-domain books and made-up podcasts, with covers and real lengths. Its server (`http://localhost:13380`, user `root`, password `cabs-screenshots-password`) takes about four minutes to fill:

```bash
scripts/screenshot-server.py start
```

On an iPhone 18 Pro simulator in dark mode, with the status bar at 09:41, sign in to it:

```bash
xcrun simctl status_bar booted override --time 09:41 --dataNetwork wifi --wifiMode active --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
```

The Inbox only takes in what arrives after that, so then:

```bash
scripts/screenshot-server.py arrive
```

Play Moby-Dick from the mini player, so it plays in every screen. Save each screen (`xcrun simctl io booted screenshot screen.png`) as WebP at half size, 603×1311 (`sips -Z 1311 screen.png && cwebp -q 80 screen.png -o screen.webp`), and stop the server with `scripts/screenshot-server.py stop`.

## Release

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org). `feat:` and `fix:` commits make a release and go into its changelog, so write their subjects for the people who use Cabs. `docs:`, `test:`, `refactor:`, `chore:` and `ci:` don't make a release.

[release-please](https://github.com/googleapis/release-please) keeps a release PR open with the next version and its changelog: a `feat:` raises the minor version, a `fix:` the patch. Merging it sets `Config/Version.xcconfig`, updates `CHANGELOG.md`, tags the version and publishes a GitHub release. Then [`release.yml`](.github/workflows/release.yml) builds that version for the iPhone and the Mac, signs both and uploads them to App Store Connect, and TestFlight gives them to the Me group. [`scripts/what-to-test.swift`](scripts/what-to-test.swift) puts the version's notes from `CHANGELOG.md` in each build's What to Test, which TestFlight shows with it. The two are separate jobs, so one can fail without the other. If a step fails, fix the cause and re-run the failed job. The build number is the run's attempt, so a rerun uploads the version again as the next build.

The Mac app is for TestFlight only so far. Don't submit it to App Review: on the App Store it would take the place of the iPhone app on Macs (see the plan's [Mac](docs/PLAN.md#mac) section).

Everything the workflow signs and uploads with lives in the `app-store` environment's secrets, which only those jobs can read, and only on `main`. There is no approval step, so merging a release PR uploads it. A distribution certificate can't be limited to one app, but the profiles next to it cover only Cabs, and an App Store build can't be installed until it's uploaded. The key has the Developer role, which can upload builds but can't submit them for App Review.

Setup, once. The certificates and profiles expire after a year, so each year redo steps 1 and 2 and their six secrets.

1. In Xcode › Settings › Accounts › Manage Certificates, add an Apple Distribution certificate for GitHub, then Control-click it and export it as `Cabs.p12` with a password. Do the same with a Mac Installer Distribution certificate, as `CabsInstaller.p12`: it signs the package the Mac app is uploaded in.
2. In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/profiles/list), add an App Store Connect profile for `com.mosattler.cabs` with the Apple Distribution certificate, name it `Cabs App Store` and download it. Then add a Mac App Store Connect profile the same way, named `Cabs Mac App Store`.
3. In App Store Connect › Users and Access › Integrations › App Store Connect API, generate a team key with the Developer role and download it. This one doesn't expire.
4. In App Store Connect › Cabs, click Add Platform and add macOS. In TestFlight, make Me an internal group with automatic distribution on.
5. In the repository's Settings › Environments, create an environment named `app-store`, and limit its deployment branches to `main`. Then add its secrets from the folder with the downloaded files:

   ```bash
   base64 -i Cabs.p12 | gh secret set DIST_CERT_P12 --env app-store --repo MoSattler/cabs
   ```

   ```bash
   gh secret set DIST_CERT_PASSWORD --env app-store --repo MoSattler/cabs
   ```

   ```bash
   base64 -i Cabs_App_Store.mobileprovision | gh secret set APP_STORE_PROFILE --env app-store --repo MoSattler/cabs
   ```

   ```bash
   base64 -i CabsInstaller.p12 | gh secret set MAC_INSTALLER_CERT_P12 --env app-store --repo MoSattler/cabs
   ```

   ```bash
   gh secret set MAC_INSTALLER_CERT_PASSWORD --env app-store --repo MoSattler/cabs
   ```

   ```bash
   base64 -i Cabs_Mac_App_Store.provisionprofile | gh secret set MAC_APP_STORE_PROFILE --env app-store --repo MoSattler/cabs
   ```

   ```bash
   gh secret set ASC_KEY --env app-store --repo MoSattler/cabs < AuthKey_KEYID.p8
   ```

   ```bash
   gh secret set ASC_KEY_ID --env app-store --repo MoSattler/cabs
   ```

   ```bash
   gh secret set ASC_ISSUER_ID --env app-store --repo MoSattler/cabs
   ```

   The key ID is in the key's file name, and the issuer ID is above the list of keys. Then delete the downloaded files.

## AltStore PAL

Cabs is also on [AltStore PAL](https://faq.altstore.io/developers/distribute-with-altstore-pal), the alternative app marketplace in the EU, Japan and Brazil. Its source is [`docs/altstore-pal.json`](docs/altstore-pal.json), which the website serves at https://mosattler.github.io/cabs/altstore-pal.json. AltStore PAL installs the package Apple makes for each version it approves for the App Store, which also notarizes it, so there's no separate review.

Once Apple approves a version, copy its Alternative Distribution Package ID from [App Store Connect](https://appstoreconnect.apple.com/apps) › Cabs › Distribution, next to the version, and run [`altstore-pal.yml`](.github/workflows/altstore-pal.yml) with it:

```bash
gh workflow run altstore-pal.yml --repo MoSattler/cabs -f adp_id=ADP_ID
```

[`scripts/altstore-pal.py`](scripts/altstore-pal.py) waits for AltStore to process the package, attaches its files unchanged to the version's GitHub release and adds the version to the source, newest first. The listing comes from `fastlane/metadata/en-US`, and the permissions AltStore checks before installing come from the tagged project. The workflow pushes the source to `main` and rebuilds the website. Reading the package ID takes the Account Holder, Admin, App Manager or Marketing role, more than the release key's Developer role, so it's typed in.

Setup, once, as Account Holder:

1. In [App Store Connect](https://appstoreconnect.apple.com), click your name › Edit Profile and copy the Developer ID.
2. Register it with AltStore, with an email address AltStore can reach you at. The answer has a token.

   ```bash
   curl -H "Content-Type: application/json" -d '{"developerID": "DEVELOPER_ID", "email": "EMAIL"}' https://api.altstore.io/register
   ```

3. In App Store Connect › Users and Access › Integrations › Marketplace, add a marketplace with the token, select Cabs, and choose Yes, send notifications, so Apple tells AltStore about each new package.
