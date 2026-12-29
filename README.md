<div align="center">

<img src="docs/icon.svg" width="96" alt="">

# Cabs

**Your [Audiobookshelf](https://www.audiobookshelf.org) books and podcasts, in one queue.**

An iPhone app for your own Audiobookshelf server.<br>
New episodes and books land in your Inbox. You pick what goes in the Queue, and the Queue is what plays next.<br>
Cabs is an independent app, not affiliated with Audiobookshelf.

<a href="https://apps.apple.com/app/cabs-player/id6840357021"><img src="https://toolbox.marketingtools.apple.com/api/v2/badges/download-on-the-app-store/black/en-us" height="48" alt="Download on the App Store"></a>

[![Latest release](https://img.shields.io/github/v/release/MoSattler/cabs?color=f4a72a&labelColor=16181c)](https://github.com/MoSattler/cabs/releases/latest)
![iOS 17 or newer](https://img.shields.io/badge/iOS-17%2B-f4a72a?labelColor=16181c)
[![MIT License](https://img.shields.io/github/license/MoSattler/cabs?color=f4a72a&labelColor=16181c)](LICENSE)

[Install](#install) · [Features](#features) · [Website](https://mosattler.github.io/cabs/) · [Contributing](CONTRIBUTING.md)

<img src="docs/screenshots/inbox.webp" width="31%" alt="The Inbox: new podcast episodes and books, each with its length, date and a short description">
<img src="docs/screenshots/player.webp" width="31%" alt="The player: Moby-Dick at chapter 28, Ahab, with skip buttons, the time heard and left in the whole book, and the sleep timer and speed">
<img src="docs/screenshots/queue.webp" width="31%" alt="The Queue: Moby-Dick, three podcast episodes and Pride and Prejudice in one list, with the mini player at the bottom">

</div>

> [!IMPORTANT]
> Cabs is early software. Expect rough edges.
>
> Bug reports and ideas are very welcome: please [open an issue](https://github.com/MoSattler/cabs/issues/new). To help with code, start with [CONTRIBUTING.md](CONTRIBUTING.md).

## Features

Nothing plays until you choose it. If you know Castro, you already know Cabs.

- **Inbox.** New podcast episodes and newly added books land here. Play one now, play it next, add it to the end of the Queue, or archive it.
- **One Queue.** What you want to hear, in the order you want. Books and episodes share one list, and you drag to reorder. When something finishes, it leaves the Queue and the next one starts.
- **Downloads that look after themselves.** Everything in the Queue downloads on Wi‑Fi, or over cellular if you allow it, so it plays offline. Finish it, and the download is deleted.
- **A player for long listens.** Chapters, bookmarks, a sleep timer and speeds from 0.8× to 2.2×. Control it from the Lock Screen, and play to AirPlay speakers.
- **Find and follow podcasts.** Search for a show, or paste its feed's address (private feeds too), and subscribe. Your server fetches new episodes, and they land in your Inbox.
- **Settings for each show.** Send a show's new episodes to the Inbox, straight to the Queue, or skip them. Give each show its own speed and skip its intro.
- **Your whole library.** Your podcasts and your books, each in an A–Z list with search and a letter index.
- **Progress that follows you.** Where you are and what is in your Queue are saved to your server, so you can carry on in the Audiobookshelf web app or on another device.
- **Only your server.** No extra account, no ads, no tracking. Cabs talks to your own server and nothing else, apart from artwork in the podcast search. Sign in with a password or single sign-on; the sign-in stays in the Keychain.

<p align="center">
<img src="docs/screenshots/inbox-actions.webp" width="24%" alt="An Inbox row opened to show its buttons: Play, Play Next, Play Last and Archive">
<img src="docs/screenshots/podcast.webp" width="24%" alt="A podcast's page with its artwork, Show Settings and its episodes">
<img src="docs/screenshots/chapters.webp" width="24%" alt="The chapters of Moby-Dick: the ones heard are ticked, and the current one shows the time left">
<img src="docs/screenshots/library.webp" width="24%" alt="The Library's books from A to Z, with search, a letter index and a switch to the podcasts">
</p>

## Install

You need:

- an iPhone with iOS 17 or newer
- an Audiobookshelf server, version 2.26 or newer, that your iPhone can reach, and an account on it

Get [Cabs Player on the App Store](https://apps.apple.com/app/cabs-player/id6840357021). It is free.

To build it yourself instead, use Xcode 16 or newer on a Mac:

```bash
git clone https://github.com/MoSattler/cabs.git
```

Open `Cabs.xcodeproj`. Under Signing & Capabilities, pick your team and a bundle identifier of your own. Then run the **Cabs** scheme on your iPhone.

**Single sign-on**: a server admin adds `cabs://oauth` under Settings › Authentication › Allowed Mobile Redirect URIs in Audiobookshelf. Cabs then offers your server's single sign-on button.

More answers, such as what to do when Cabs can't find your server, are on the [support page](https://mosattler.github.io/cabs/support/).

## Something not working?

In Cabs, open Settings (the gear in the Library) and tap **Share diagnostic log**. It saves what Cabs did since it last started as a text file you can attach to an [issue](https://github.com/MoSattler/cabs/issues/new). It never contains your password, sign-in, server address or titles, and it stays on your iPhone until you share it.

## Contributing

Cabs is built with SwiftUI. Everything except the app's entry point lives in the `CabsKit` Swift package, which also builds for macOS, so most tests run without a simulator. A throwaway Audiobookshelf server with sample books and podcasts comes with it.

How to build, test, read the logs, open a pull request and release: [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
