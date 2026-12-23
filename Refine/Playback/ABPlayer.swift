import AVFoundation
import MediaPlayer
import Observation

/// Plays the original and the restored file in lockstep, so switching between them is instant and
/// stays on the same beat.
///
/// Each version has its own `AVPlayer`, both started together (`PlayerPair`); switching crossfades their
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
    /// Whether the singer is turned down, in both versions, to `voiceLevel`.
    var isVoiceReduced = false {
        didSet { if isVoiceReduced != oldValue { matchVoiceStage() } }
    }
    /// How much of the voice stays while it is turned down, from 0 (none) to 1 (all of it).
    var voiceLevel: Float = 0 {
        didSet {
            pair?.setVoiceLevel(voiceLevel)
            incoming?.setVoiceLevel(voiceLevel)
        }
    }
    /// Whether the switch was just changed, and the music hasn't followed yet.
    private(set) var isVoiceChanging = false
    /// Why the singer couldn't be turned down.
    var voiceFailure: String?

    @ObservationIgnored private var files: (original: URL, restored: URL?)?
    @ObservationIgnored private var pair: PlayerPair?
    /// The pair about to take over from `pair`, and how much of the sound comes from it.
    @ObservationIgnored private var incoming: PlayerPair?
    @ObservationIgnored private var incomingShare: Float = 0
    @ObservationIgnored private var handover: Task<Void, Never>?
    /// When the track starts, and from where: the position follows this clock rather than either player's.
    @ObservationIgnored private var origin: (hostTime: TimeInterval, position: TimeInterval)?
    /// An interruption stopped the track, and nothing was asked for since: it can go on when the interruption ends.
    @ObservationIgnored private var wasInterrupted = false
    @ObservationIgnored private var envelopes: (original: [Float], restored: [Float]) = ([], [])
    @ObservationIgnored private var envelopeReading: Task<Void, Never>?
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
        let files = (original: original, restored: restored)
        let next = try await makePair(from: files)
        // Players still being brought in are for the files before.
        handover?.cancel()
        handover = nil
        isVoiceChanging = false
        self.files = files
        duration = next.duration
        currentTime = min(currentTime, duration)
        hasRestored = next.hasRestored
        // The picker only offers the versions this track has: a track with no restoration plays the original.
        if !hasRestored { source = .original }
        restoredMix = source == .restored ? 1 : 0
        adopt(next)
        readEnvelopes(of: files)
        // The switch may have changed while the files were loading.
        matchVoiceStage()
    }

    /// The players asked for. When the voice can't be isolated, the files play as they are and the switch goes back.
    private func makePair(from files: (original: URL, restored: URL?)) async throws -> PlayerPair {
        if isVoiceReduced {
            do {
                return try await PlayerPair(original: files.original, restored: files.restored, voiceLevel: voiceLevel)
            } catch let error as VoiceReducerError {
                isVoiceReduced = false
                voiceFailure = error.localizedDescription
            }
        }
        return try await PlayerPair(original: files.original, restored: files.restored, voiceLevel: nil)
    }

    /// Makes a pair the one that plays, and lets go of the one before.
    private func adopt(_ next: PlayerPair) {
        removeObservers()
        pair?.pause()
        pair = next
        incoming = nil
        incomingShare = 0
        next.setVoiceLevel(voiceLevel)
        applyVolumes()
        if !isPlaying { next.seek(to: currentTime) }

        let interval = CMTime(value: 1, timescale: 20)
        timeObserver = next.leader.addPeriodicTimeObserver(forInterval: interval, queue: .main) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if let item = next.leader.currentItem {
            itemObservers.append(NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { @Sendable [weak self] _ in
                Task { @MainActor in self?.stop() }
            })
        }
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
        guard pair != nil else { return }
        wasInterrupted = false
        guard activateAudioSession() else { return }
        updateRoute()
        if currentTime >= duration - 0.05 { currentTime = 0 }
        isPlaying = true
        start(at: currentTime)
        registerRemoteCommands()
        publishNowPlaying()
    }

    func pause() {
        currentTime = playbackTime()
        endHandover()
        pair?.pause()
        origin = nil
        wasInterrupted = false
        isPlaying = false
        level = 0
        publishNowPlaying()
    }

    func stop() {
        endHandover()
        pair?.pause()
        origin = nil
        wasInterrupted = false
        isPlaying = false
        currentTime = 0
        level = 0
        unregisterRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func seek(to time: TimeInterval) {
        currentTime = min(max(time, 0), duration)
        endHandover()
        if isPlaying {
            start(at: currentTime)
        } else {
            pair?.seek(to: currentTime)
        }
        publishNowPlaying()
    }

    /// Starts the players at `position`, a moment from now.
    private func start(at position: TimeInterval) {
        guard let pair else { return }
        let hostTime = Self.hostTime() + pair.startLead
        origin = (hostTime, position)
        pair.start(at: position, heardAt: hostTime)
    }

    /// Where the track is, following the shared clock. Without one, the player's own position is the truth.
    private func playbackTime(at hostTime: TimeInterval = hostTime()) -> TimeInterval {
        if let origin {
            // Until the scheduled start, the track waits at its position rather than before it.
            return min(origin.position + max(hostTime - origin.hostTime, 0), duration)
        }
        guard let seconds = pair?.leader.currentTime().seconds, seconds.isFinite else { return currentTime }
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

    private func removeObservers() {
        if let timeObserver { pair?.leader.removeTimeObserver(timeObserver) }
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

    // MARK: - Voice

    /// Brings in players with or without the voice stage, until the ones playing are the ones asked for.
    private func matchVoiceStage() {
        guard handover == nil, pair?.reducesVoice == !isVoiceReduced else { return }
        isVoiceChanging = true
        handover = Task { [weak self] in
            while let self, let files, let pair, pair.reducesVoice != isVoiceReduced {
                do {
                    let next = try await makePair(from: files)
                    guard !Task.isCancelled else { return }
                    await handOver(to: next)
                } catch {
                    guard !Task.isCancelled else { return }
                    isVoiceReduced = pair.reducesVoice
                    voiceFailure = error.localizedDescription
                }
            }
            guard !Task.isCancelled else { return }
            self?.handover = nil
            self?.isVoiceChanging = false
        }
    }

    /// Setting up the voice stage on players that are running would silence them for a moment. New ones start unheard
    /// on the same clock instead, and take over once their sound is there: the music goes on, only the singer fades.
    private func handOver(to next: PlayerPair) async {
        guard isPlaying else { return adopt(next) }
        incoming = next
        next.setVoiceLevel(voiceLevel)
        applyVolumes()
        let hostTime = Self.hostTime() + next.startLead
        next.start(at: playbackTime(at: hostTime), heardAt: hostTime)
        try? await Task.sleep(for: .seconds(next.startLead + 0.05))

        let steps = 16
        for step in 1...steps {
            // Paused or moved in the meantime: the new pair already has the track.
            guard incoming === next else { return }
            incomingShare = Float(step) / Float(steps)
            applyVolumes()
            try? await Task.sleep(for: .milliseconds(16))
        }
        endHandover()
        // They may have reached the end of the track before anyone listened for it.
        if isPlaying, next.leader.currentTime().seconds >= duration - 0.01 { stop() }
    }

    /// Lets the pair being brought in have the track at once, for a change it couldn't follow.
    private func endHandover() {
        if let incoming { adopt(incoming) }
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
        applyVolumes()
    }

    private func crossfade() {
        let target: Float = source == .restored ? 1 : 0
        let from = restoredMix
        fade?.cancel()
        fade = Task { [weak self] in
            let steps = 8
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                self?.restoredMix = from + (target - from) * Float(step) / Float(steps)
                self?.applyVolumes()
                try? await Task.sleep(for: .milliseconds(4))
            }
        }
    }

    private func applyVolumes() {
        let original = (1 - restoredMix) * trims.original, restored = restoredMix * trims.restored
        pair?.setVolumes(original: original * (1 - incomingShare), restored: restored * (1 - incomingShare))
        incoming?.setVolumes(original: original * incomingShare, restored: restored * incomingShare)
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

    /// The background breathes with the music: levels read ahead of time, off the main actor.
    private func readEnvelopes(of files: (original: URL, restored: URL?)) {
        envelopeReading?.cancel()
        envelopeReading = Task { [weak self] in
            let original = await Self.envelope(of: files.original)
            let restored = if let url = files.restored { await Self.envelope(of: url) } else { [Float]() }
            if !Task.isCancelled { self?.envelopes = (original, restored) }
        }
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
