# Changelog

## [1.2.0](https://github.com/MoSattler/cabs/compare/v1.1.1...v1.2.0) (2026-11-30)


### Features

* Cabs keeps a diagnostic log on your iPhone, so a problem can be traced afterwards. It stays on the phone unless you share a diagnostic report yourself ([2735639](https://github.com/MoSattler/cabs/commit/27356390c24bcefecb4eb3f78e5db816be020977))
* Settings › Share diagnostic log sends Cabs' log as a text file, by Mail, Messages, AirDrop or to Files ([4ac94fd](https://github.com/MoSattler/cabs/commit/4ac94fd9f93fadc98dea3207f97edb5cc22f08ed))


### Bug Fixes

* A stream that stops partway no longer marks the episode as played and takes it off the Queue; it stops where it got to, and Play carries on from there ([a05fda4](https://github.com/MoSattler/cabs/commit/a05fda457c84c65496a864101686847b278841b1))
* The player's scrubber spans the whole book or episode, as in Castro, with time heard and time left, instead of only the current chapter ([6dcb922](https://github.com/MoSattler/cabs/commit/6dcb922daa15cc44212a8361e4bb132b20172012))
* While audio is still loading, a turning ring around play/pause shows it, as in Castro, instead of looking stuck ([b5f99ee](https://github.com/MoSattler/cabs/commit/b5f99ee6896caf883d42a322d90f8ab40446c1f0))


### Reverts

* The check that took a file ending far short of its length for a cut-off stream, since it also stopped some MP3 episodes at their real end ([543c9cd](https://github.com/MoSattler/cabs/commit/543c9cd8236a919adaf737c5cb3aba59109034f9))

## [1.1.1](https://github.com/MoSattler/cabs/compare/v1.1.0...v1.1.1) (2026-11-30)


### Bug Fixes

* A download waiting for Wi-Fi says so in the Queue, as in Castro, instead of sitting at 0% ([4180b03](https://github.com/MoSattler/cabs/commit/4180b03c3f83f0fd809bc9e8cf00f969275f0856))
* After "End of chapter" stops at the end of an episode, the next episode stays silent instead of playing while shown as paused ([6829c67](https://github.com/MoSattler/cabs/commit/6829c67e7737aa96e27f4bd1361b3227a8115f6b))

## [1.1.0](https://github.com/MoSattler/cabs/compare/v1.0.0...v1.1.0) (2026-11-29)


### Features

* Search takes a podcast feed's address too, private feeds included: paste it to find the podcast and subscribe ([6c092a0](https://github.com/MoSattler/cabs/commit/6c092a02cba98baceda903c5d43cf2476144b30b))


### Bug Fixes

* The sleep timer keeps running when the next episode starts, and "End of chapter" stops at the end of an episode ([0a8a201](https://github.com/MoSattler/cabs/commit/0a8a2015d479f78fcbb7c35de00426081e02c4fb))

## [1.0.0](https://github.com/MoSattler/cabs/compare/v0.3.0...v1.0.0) (2026-11-28)


### Miscellaneous Chores

* release 1.0.0 ([5f451fd](https://github.com/MoSattler/cabs/commit/5f451fdc8fef2992dff1493642326e444fb5b56b))

## [0.3.0](https://github.com/MoSattler/cabs/compare/v0.2.0...v0.3.0) (2026-11-28)


### Features

* Settings shows which version and build you have, with links to the website, support, privacy policy and source code ([5ee90ec](https://github.com/MoSattler/cabs/commit/5ee90ecd8979f8383e50229dd9d9e05ef3af9a63))

## [0.2.0](https://github.com/MoSattler/cabs/compare/v0.1.1...v0.2.0) (2026-11-28)


### Features

* Episodes show their own picture before they are downloaded ([1868ce5](https://github.com/MoSattler/cabs/commit/1868ce581533370ef18bcba392a71826af73c6b2))

## [0.1.1](https://github.com/MoSattler/cabs/compare/v0.1.0...v0.1.1) (2026-11-28)


### Bug Fixes

* A subscribed podcast keeps its description ([faa08cc](https://github.com/MoSattler/cabs/commit/faa08cca50ae1779192d5be47cfe04acf6f2342f))
* Descriptions no longer show a website's page-builder codes ([faa08cc](https://github.com/MoSattler/cabs/commit/faa08cca50ae1779192d5be47cfe04acf6f2342f))
* New episodes reach the Inbox without a manual refresh ([faa08cc](https://github.com/MoSattler/cabs/commit/faa08cca50ae1779192d5be47cfe04acf6f2342f))
* Pages keep their layout while they load instead of shifting ([faa08cc](https://github.com/MoSattler/cabs/commit/faa08cca50ae1779192d5be47cfe04acf6f2342f))
