import Foundation
import MediaPlayer

/// Lock screen, Control Center and headphone controls for the Player.
@MainActor
final class NowPlaying {
    private weak var player: Player?
    #if os(iOS)
    private var artwork: MPMediaItemArtwork?
    #endif

    func connect(_ player: Player) {
        self.player = player
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.player?.resume() }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.player?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.player?.togglePlayPause() }
            return .success
        }
        commands.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.perform { await $0.skip(by: -$0.skipBackSeconds) } }
            return .success
        }
        commands.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.perform { await $0.skip(by: $0.skipForwardSeconds) } }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            MainActor.assumeIsolated { self?.perform { await $0.seek(to: position) } }
            return .success
        }
    }

    func update(from player: Player) {
        guard let loaded = player.loaded else {
            clear()
            return
        }
        let commands = MPRemoteCommandCenter.shared()
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: player.skipBackSeconds)]
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: player.skipForwardSeconds)]
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: player.currentChapter?.title ?? loaded.title,
            MPMediaItemPropertyAlbumTitle: loaded.isEpisode ? loaded.item.title : loaded.title,
            MPMediaItemPropertyPlaybackDuration: player.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? Double(player.rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(player.rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        // A running sleep timer takes the author's line, as in Castro.
        if let line = player.sleepNote ?? loaded.author { info[MPMediaItemPropertyArtist] = line }
        #if os(iOS)
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        #endif
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = player.isPlaying ? .playing : .paused
    }

    /// `own` is the episode's own picture, shown in place of the podcast's cover.
    func loadArtwork(for item: LibraryItem?, own: Data?, client: APIClient) {
        #if os(iOS)
        artwork = nil
        guard let item else { return }
        Task {
            var data = own
            if data == nil { data = try? await client.cover(of: item, width: 600) }
            guard let data, let image = UIImage(data: data) else { return }
            artwork = Self.artwork(image)
            if let player { update(from: player) }
        }
        #endif
    }

    #if os(iOS)
    /// Built outside the main actor: iOS asks for the image on a background queue, and a closure
    /// made on the main actor would be isolated to it and trap when called there.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    #endif

    func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func perform(_ action: @escaping @MainActor (Player) async -> Void) {
        guard let player else { return }
        Task { await action(player) }
    }
}
