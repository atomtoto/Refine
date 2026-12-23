import SwiftUI

/// Floating transport: play/pause, position, the instant A/B switch, and the singer's level.
struct PlayerDeck: View {
    @Bindable var player: ABPlayer

    private var position: TimeInterval { player.scrubbedTime ?? player.currentTime }

    var body: some View {
        VStack(spacing: 12) {
            if player.hasRestored {
                Picker("Écoute", selection: $player.source) {
                    Text("Original").tag(ABPlayer.Source.original)
                    Text("Restauré").tag(ABPlayer.Source.restored)
                }
                .pickerStyle(.segmented)
                .platformSensoryFeedback(.selection, trigger: player.source)
            }

            HStack(spacing: 14) {
                Button {
                    player.togglePlayback()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .font(.title2)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Lecture")

                VStack(spacing: 2) {
                    Slider(
                        value: Binding(
                            get: { position },
                            set: { player.scrubbedTime = $0 }),
                        in: 0...max(player.duration, 0.1)
                    ) { editing in
                        if !editing, let target = player.scrubbedTime {
                            player.seek(to: target)
                            player.scrubbedTime = nil
                        }
                    }
                    .accessibilityLabel("Position")

                    HStack {
                        Text(position.playbackTime)
                        Spacer()
                        Text("-" + (player.duration - position).playbackTime)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }

                if VoiceReducer.isAvailable {
                    Toggle(isOn: $player.isVoiceReduced) {
                        Label("Retirer la voix", systemImage: "music.microphone")
                            .symbolEffect(.pulse, isActive: player.isVoiceChanging)
                    }
                    .toggleStyle(.button)
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .help("Retirer la voix")
                    .platformSensoryFeedback(.selection, trigger: player.isVoiceReduced)
                }
            }

            if player.isVoiceReduced {
                Slider(value: $player.voiceLevel, in: 0...1) {
                    Text("Voix")
                } minimumValueLabel: {
                    Image(systemName: "microphone.slash").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "music.microphone").accessibilityHidden(true)
                }
                .foregroundStyle(.secondary)
                .accessibilityValue(Text(player.voiceLevel, format: .percent.precision(.fractionLength(0))))
            }

            if player.hasRestored, player.isLoudnessMatched {
                Label("Volumes égalisés pour une comparaison honnête.", systemImage: "speaker.wave.2")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            #if os(iOS)
            // Only `AVAudioSession` knows the output: Bluetooth re-encodes it, AirPods can spatialise it.
            if player.isSpatialAudioEnabled {
                Label("Audio spatial disponible : réglez-le depuis le centre de contrôle.", systemImage: "airpods")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if player.isBluetoothOutput {
                Label(
                    "Écoute Bluetooth : le casque recompresse le son. Comparez de préférence en filaire.",
                    systemImage: "headphones")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            #endif
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 30))
        .animation(.default, value: player.isVoiceReduced)
    }
}
