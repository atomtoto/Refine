import AVFoundation

/// The original and the restored file, each in its own `AVPlayer`, started on the same beat.
///
/// A pair plays the files as they are, or with the singer turned down. Each version then goes through a voice stage,
/// whose sound comes out a little late, by a delay that depends on the file: starting that much earlier keeps both
/// together.
@MainActor
final class PlayerPair {
    private struct Version {
        var player: AVPlayer
        var duration: TimeInterval
        var voice: VoiceTap?
        /// How far the sound comes out behind the player's own clock.
        var latency: TimeInterval = 0
    }

    private let original: Version
    private let restored: Version?

    var duration: TimeInterval { original.duration }
    var hasRestored: Bool { restored != nil }
    var reducesVoice: Bool { original.voice != nil }
    /// The player whose clock and end are those of the track.
    var leader: AVPlayer { original.player }

    private var versions: [Version] { [original, restored].compactMap { $0 } }

    /// Loads both files, ready to be started at a precise time.
    /// - Parameter voiceLevel: how much of the singer stays, or `nil` to play the files as they are.
    init(original: URL, restored: URL?, voiceLevel: Float?) async throws {
        self.original = try await Self.load(original, voiceLevel: voiceLevel)
        self.restored = if let restored { try await Self.load(restored, voiceLevel: voiceLevel) } else { nil }
    }

    private static func load(_ url: URL, voiceLevel: Float?) async throws -> Version {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        let item = AVPlayerItem(asset: asset)
        // Stereo is eligible for spatialisation too, not only multichannel.
        item.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        var voice: VoiceTap?
        if let voiceLevel, let track = try await asset.loadTracks(withMediaType: .audio).first {
            voice = VoiceTap(level: voiceLevel)
            try voice?.attach(to: item, track: track)
        }
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        // Local files are ready within a few frames.
        for _ in 0..<250 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(20))
        }
        if item.status != .readyToPlay { throw item.error ?? CocoaError(.fileReadCorruptFile) }
        return Version(
            player: player, duration: duration.isFinite ? duration : 0,
            voice: voice, latency: try await voice?.latency() ?? 0)
    }

    // MARK: - Transport

    /// How far ahead a start is scheduled, so each player has time to seek there. The system hands a voice stage its
    /// sound a third of a second early: with less notice than that, the first notes would be missing.
    var startLead: TimeInterval {
        guard reducesVoice else { return 0.1 }
        return 0.5 + (versions.map(\.latency).max() ?? 0)
    }

    /// Starts both versions so that `position` is heard at `hostTime`.
    func start(at position: TimeInterval, heardAt hostTime: TimeInterval) {
        let time = CMTime(seconds: position, preferredTimescale: 44_100)
        for version in versions {
            let start = CMTime(seconds: hostTime - version.latency, preferredTimescale: 1_000_000_000)
            version.player.setRate(1, time: time, atHostTime: start)
        }
    }

    func pause() {
        versions.forEach { $0.player.pause() }
    }

    func seek(to position: TimeInterval) {
        let time = CMTime(seconds: position, preferredTimescale: 44_100)
        versions.forEach { $0.player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    // MARK: - Mix

    func setVolumes(original: Float, restored: Float) {
        self.original.player.volume = original
        self.restored?.player.volume = restored
    }

    func setVoiceLevel(_ level: Float) {
        versions.forEach { $0.voice?.level = level }
    }
}
