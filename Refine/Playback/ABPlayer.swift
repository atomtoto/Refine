import AVFoundation
import MediaPlayer
import Observation

/// Plays the original and the restored file in lockstep, so switching between them is instant and
/// stays on the same beat.
///
/// Each version has its own `AVPlayer`, both started together; switching crossfades their
/// volumes. Playing through `AVPlayer` (rather than an audio engine) is what lets the system offer Spatial
/// Audio — stereo spatialisation and head tracking — in Control Center with AirPods, and the app publishes
/// itself as Now Playing for the lock screen (iOS), the Control Center and the Mac's playback keys.
@MainActor
@Observable
final class ABPlayer {
    enum Source: Hashable {
        case original, restored
    }

    private(set) var isPlaying = false
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Where the listener is dragging the position, until they let go and the track moves there.
    var scrubbedTime: TimeInterval?
    private(set) var hasRestored = false
    /// Smoothed output level, 0…1.
    private(set) var level: Float = 0
    /// Bluetooth headphones re-encode everything, which narrows the audible gap between versions.
    private(set) var isBluetoothOutput = false
    /// Whether the output can spatialise this audio and the listener allows it (Control Center).
    private(set) var isSpatialAudioEnabled = false
    /// Whether the louder version is turned down to the other's loudness, so neither wins by volume alone.
    private(set) var isLoudnessMatched = false
    var source: Source = .original {
        didSet { if source != oldValue { crossfade() } }
    }

    @ObservationIgnored private var originalPlayer: AVPlayer?
    @ObservationIgnored private var restoredPlayer: AVPlayer?
    /// When the track starts, and from where: the position follows this clock rather than either player's.
    @ObservationIgnored private var origin: (hostTime: TimeInterval, position: TimeInterval)?
    /// Playback was asked for before the track could start: the next `load` starts it.
    @ObservationIgnored private var waitsToPlay = false
    /// An interruption stopped the track, and nothing was asked for since: it can go on when the interruption ends.
    @ObservationIgnored private var wasInterrupted = false
    @ObservationIgnored private var envelopes: (original: [Float], restored: [Float]) = ([], [])
    @ObservationIgnored private var timeObserver: Any?
    /// Registration tokens: `nonisolated` so the `deinit` can hand them back, touched on the main actor otherwise.
    @ObservationIgnored nonisolated(unsafe) private var itemObservers: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated(unsafe) private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var nowPlaying: [String: Any] = [:]
    @ObservationIgnored private var fade: Task<Void, Never>?
    @ObservationIgnored private var restoredMix: Float = 0
    @ObservationIgnored private var trims: (original: Float, restored: Float) = (1, 1)

    init() {
        updateRoute()
        #if os(iOS)
        // The output changes under the app — headphones in, AirPods connected, spatial audio switched — and only
        // `AVAudioSession` announces it.
        let center = NotificationCenter.default
        for name in [AVAudioSession.routeChangeNotification, AVAudioSession.spatialPlaybackCapabilitiesChangedNotification] {
            sessionObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { @Sendable [weak self] _ in
                Task { @MainActor in self?.updateRoute() }
            })
        }
        // The system also stops the players on its own, without a word to them: headphones unplugged, a call.
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { @Sendable [weak self] notification in
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            MainActor.assumeIsolated { self?.outputDisconnected() }
        })
        sessionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { @Sendable [weak self] notification in
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            MainActor.assumeIsolated {
                switch type.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) {
                case .began: self?.interruptionBegan()
                case .ended: self?.interruptionEnded(shouldResume: shouldResume)
                default: break
                }
            }
        })
        #endif
    }

    deinit {
        // An observer added by block keeps its registration until it is removed.
        for observer in sessionObservers + itemObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Loading

    func load(original: URL, restored: URL?) async throws {
        stop()
        removeTimeObserver()

        let (originalPlayer, originalDuration) = try await Self.makePlayer(url: original)
        var restoredPlayer: AVPlayer?
        if let restored { restoredPlayer = try await Self.makePlayer(url: restored).player }
        self.originalPlayer = originalPlayer
        self.restoredPlayer = restoredPlayer
        duration = originalDuration
        currentTime = min(currentTime, duration)
        hasRestored = restoredPlayer != nil
        // The picker only offers the versions this track has: a track with no restoration plays the original.
        if !hasRestored { source = .original }
        // Both versions must be here before the mix reads them, or the fades would hit a `nil` player.
        applyVolumes(restoredMix: hasRestored && source == .restored ? 1 : 0)

        let interval = CMTime(value: 1, timescale: 20)
        timeObserver = originalPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if let item = originalPlayer.currentItem {
            itemObservers.append(NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { @Sendable [weak self] _ in
                Task { @MainActor in self?.stop() }
            })
        }

        // The background breathes with the music: levels read ahead of time, off the main actor.
        let originalEnvelope = await Self.envelope(of: original)
        let restoredEnvelope = if let restored { await Self.envelope(of: restored) } else { [Float]() }
        envelopes = (originalEnvelope, restoredEnvelope)
        startIfWaiting()
    }

    /// A player whose item is ready, so it can be started at a precise time.
    private static func makePlayer(url: URL) async throws -> (player: AVPlayer, duration: TimeInterval) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration).seconds
        let item = AVPlayerItem(asset: asset)
        // Stereo is eligible for spatialisation too, not only multichannel.
        item.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = false
        // Local files are ready within a few frames.
        for _ in 0..<250 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(20))
        }
        if item.status != .readyToPlay { throw item.error ?? CocoaError(.fileReadCorruptFile) }
        return (player, duration.isFinite ? duration : 0)
    }

    /// Describes the track for Now Playing (lock screen, Control Center).
    func setNowPlaying(title: String, artist: String?, artwork: PlatformImage?) {
        nowPlaying[MPMediaItemPropertyTitle] = title
        nowPlaying[MPMediaItemPropertyArtist] = artist
        if let artwork {
            nowPlaying[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { @Sendable _ in artwork }
        } else {
            nowPlaying[MPMediaItemPropertyArtwork] = nil
        }
        if isPlaying { publishNowPlaying() }
    }

    // MARK: - Transport

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let originalPlayer, originalPlayer.currentItem?.status == .readyToPlay else { return }
        wasInterrupted = false
        guard activateAudioSession() else { return }
        updateRoute()
        if currentTime >= duration - 0.05 { currentTime = 0 }
        isPlaying = true
        // An item still loading from disk can't be told where to start yet: `load` starts it, once it is ready.
        if !start(at: currentTime) { waitsToPlay = true }
        registerRemoteCommands()
        publishNowPlaying()
    }

    func pause() {
        currentTime = playbackTime()
        players.forEach { $0.pause() }
        origin = nil
        waitsToPlay = false
        wasInterrupted = false
        isPlaying = false
        level = 0
        publishNowPlaying()
    }

    func stop() {
        players.forEach { $0.pause() }
        origin = nil
        waitsToPlay = false
        wasInterrupted = false
        isPlaying = false
        currentTime = 0
        level = 0
        unregisterRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func seek(to time: TimeInterval) {
        currentTime = min(max(time, 0), duration)
        // An item still loading can't be moved there yet: `load` starts it where the seek asked.
        if isPlaying {
            if !start(at: currentTime) { waitsToPlay = true }
        } else {
            let target = CMTime(seconds: currentTime, preferredTimescale: 44_100)
            players.forEach { $0.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) }
        }
        publishNowPlaying()
    }

    private var players: [AVPlayer] { [originalPlayer, restoredPlayer].compactMap { $0 } }

    /// Where the track is, following the shared clock. Without one, the player's own position is the truth.
    private func playbackTime() -> TimeInterval {
        if let origin {
            // Until the scheduled start, the track waits at its position rather than before it.
            let elapsed = max(Self.hostTime() - origin.hostTime, 0)
            return min(origin.position + elapsed, duration)
        }
        guard let seconds = originalPlayer?.currentTime().seconds, seconds.isFinite else { return currentTime }
        return min(max(seconds, 0), duration)
    }

    /// The position between two updates of `currentTime`, for what is redrawn at every frame. When the updates stop,
    /// it stops too: the system stops the players before it says so.
    func frameTime() -> TimeInterval {
        min(playbackTime(), currentTime + 0.25)
    }

    /// The clock both players are scheduled against, and the one the position follows: it never jumps back, unlike
    /// the calendar time a `Date` reads.
    private static func hostTime() -> TimeInterval {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    private func tick() {
        guard isPlaying else { return }
        currentTime = playbackTime()
        updateLevel()
    }

    private func removeTimeObserver() {
        if let timeObserver { originalPlayer?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        itemObservers.forEach { NotificationCenter.default.removeObserver($0) }
        itemObservers = []
    }

    // MARK: - Platform

    /// Whether the audio session is ready; a session that can't open means no sound at all, so playback waits.
    private func activateAudioSession() -> Bool {
        #if os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            return true
        } catch {
            return false
        }
        #else
        // The Mac has no audio session: `AVPlayer` plays on its own.
        return true
        #endif
    }

    /// Bluetooth re-encodes the sound and Spatial Audio is set per output, both of which only `AVAudioSession` reports.
    private func updateRoute() {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let bluetooth: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        isBluetoothOutput = outputs.contains { bluetooth.contains($0.portType) }
        isSpatialAudioEnabled = outputs.contains { $0.isSpatialAudioEnabled }
        #endif
    }

    #if os(iOS)
    /// The system has already stopped the players: the track is where they stopped, not where the clock went on to.
    private func pauseWithSystem() {
        origin = nil
        pause()
    }

    /// Headphones unplugged or disconnected: the music doesn't go on by itself through the speaker.
    private func outputDisconnected() {
        wasInterrupted = false
        if isPlaying { pauseWithSystem() }
    }

    private func interruptionBegan() {
        guard isPlaying else { return }
        pauseWithSystem()
        wasInterrupted = true
    }

    private func interruptionEnded(shouldResume: Bool) {
        if wasInterrupted, shouldResume { play() }
        wasInterrupted = false
    }
    #endif

    /// How far ahead the players are told to start, so each has time to seek there.
    private static let startLead = 0.1

    /// Starts the players at `position`; `false` until they are loaded enough to be told where. Only the version
    /// being heard matters (the crossfade silences the other), so one frame of drift between the two is inaudible.
    private func start(at position: TimeInterval) -> Bool {
        // The item may still be loading this track from disk: its rate stays at 0 until it can play.
        let ready = players.filter { $0.currentItem?.status == .readyToPlay }
        guard !ready.isEmpty else { return false }
        let when = CMTime(seconds: position, preferredTimescale: 44_100)
        #if os(iOS)
        // Both start at one host time, a tenth of a second from now, so each can seek there in time.
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
            + CMTime(seconds: Self.startLead, preferredTimescale: 1_000_000)
        origin = (hostTime.seconds, position)
        for player in ready {
            player.setRate(1, time: when, atHostTime: hostTime)
        }
        #else
        // The Mac ignores a host time: the players start together as soon as each has sought, and the position
        // follows the clock from here.
        origin = (Self.hostTime(), position)
        for player in ready {
            player.seek(to: when, toleranceBefore: .zero, toleranceAfter: .zero) { @Sendable [weak self] _ in
                Task { @MainActor in
                    guard self?.isPlaying == true else { return }
                    player.play()
                }
            }
        }
        #endif
        return true
    }

    /// The players are ready at last: start them where playback was asked to go.
    private func startIfWaiting() {
        guard waitsToPlay, start(at: currentTime) else { return }
        waitsToPlay = false
        publishNowPlaying()
    }

    // MARK: - A/B

    /// Levels both versions to the quieter one's loudness (in LUFS). Differences under 0.5 LU are left alone.
    func matchLoudness(original: Double?, restored: Double?) {
        if let original, let restored, original > -70, restored > -70, abs(original - restored) >= 0.5 {
            let quieter = min(original, restored)
            trims = (Float(pow(10, (quieter - original) / 20)), Float(pow(10, (quieter - restored) / 20)))
            isLoudnessMatched = true
        } else {
            trims = (1, 1)
            isLoudnessMatched = false
        }
        applyVolumes(restoredMix: restoredMix)
    }

    private func crossfade() {
        let target: Float = source == .restored ? 1 : 0
        let from = restoredMix
        fade?.cancel()
        fade = Task { [weak self] in
            let steps = 8
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                self?.applyVolumes(restoredMix: from + (target - from) * Float(step) / Float(steps))
                try? await Task.sleep(for: .milliseconds(4))
            }
        }
    }

    private func applyVolumes(restoredMix: Float) {
        self.restoredMix = restoredMix
        restoredPlayer?.volume = restoredMix * trims.restored
        originalPlayer?.volume = (1 - restoredMix) * trims.original
    }

    // MARK: - Level

    nonisolated static let envelopeRate = 20.0

    private func updateLevel() {
        let envelope = source == .restored && !envelopes.restored.isEmpty ? envelopes.restored : envelopes.original
        let index = Int(currentTime * Self.envelopeRate)
        guard envelope.indices.contains(index) else { return }
        let decibels = 20 * log10(max(envelope[index], 1e-6))
        let normalized = min(max((decibels + 48) / 48, 0), 1)
        level = level * 0.6 + normalized * 0.4
    }

    /// RMS every 50 ms, read once per file.
    @concurrent
    private static func envelope(of url: URL) async -> [Float] {
        guard let reader = try? AudioReader(url: url) else { return [] }
        let window = Int(AudioReader.targetSampleRate / envelopeRate)
        var envelope: [Float] = []
        var sum: Float = 0
        var count = 0
        while let block = try? reader.read(maxFrames: 65_536) {
            for sample in AudioReader.mixdown(block) {
                sum += sample * sample
                count += 1
                if count == window {
                    envelope.append((sum / Float(window)).squareRoot())
                    sum = 0
                    count = 0
                }
            }
        }
        return envelope
    }

    // MARK: - Now Playing

    private func publishNowPlaying() {
        var info = nowPlaying
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = isPlaying ? playbackTime() : currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func registerRemoteCommands() {
        guard commandTargets.isEmpty else { return }
        let commands = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { event in
                MainActor.assumeIsolated { action(event) }
                return .success
            }
            commandTargets.append((command, target))
        }
        add(commands.playCommand) { [weak self] _ in self?.play() }
        add(commands.pauseCommand) { [weak self] _ in self?.pause() }
        add(commands.togglePlayPauseCommand) { [weak self] _ in self?.togglePlayback() }
        // The Mac's Control Center offers no scrubbing, and a disabled command is left out of it.
        let position = commands.changePlaybackPositionCommand
        #if os(iOS)
        add(position) { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return }
            self?.seek(to: event.positionTime)
        }
        #else
        position.isEnabled = false
        #endif
    }

    private func unregisterRemoteCommands() {
        for (command, target) in commandTargets { command.removeTarget(target) }
        commandTargets = []
    }
}
