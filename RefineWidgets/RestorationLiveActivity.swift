import ActivityKit
import SwiftUI
import WidgetKit

/// Restoration progress on the Lock Screen and in the Dynamic Island: the track's vinyl, and a spectrum whose bars
/// light up from the lows to the rebuilt highs as the work advances.
struct RestorationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RestorationActivityAttributes.self) { context in
            LockScreenView(state: context.displayedState)
                .activityBackgroundTint(.refineNight.opacity(0.9))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.displayedState
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityVinyl(colors: state.colors, fraction: state.fraction)
                        .frame(width: 52, height: 52)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ProgressBadge(phase: state.phase, fraction: state.fraction)
                        .font(.title2.weight(.semibold))
                        .frame(maxHeight: .infinity)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    TrackTitle(state: state)
                        .frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        SpectrumProgress(phase: state.phase, fraction: state.fraction)
                            .frame(height: 30)
                        StatusLine(state: state)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                ActivityVinyl(colors: state.colors, fraction: state.fraction)
                    .frame(width: 22, height: 22)
            } compactTrailing: {
                ProgressBadge(phase: state.phase, fraction: state.fraction)
                    .font(.caption.weight(.semibold))
            } minimal: {
                switch state.phase {
                case .restoring:
                    ProgressView(value: state.fraction)
                        .progressViewStyle(.circular)
                        .tint(.refineAmber)
                default:
                    ProgressBadge(phase: state.phase, fraction: state.fraction)
                }
            }
            .keylineTint(state.colors.first ?? .refineAmber)
        }
    }
}

private extension ActivityViewContext<RestorationActivityAttributes> {
    /// A restoration whose updates stopped (iOS suspended or closed the app) reads as paused rather than stuck.
    var displayedState: RestorationActivityAttributes.ContentState {
        var state = state
        if state.phase == .restoring, isStale { state.phase = .paused }
        return state
    }
}

private extension RestorationActivityAttributes.ContentState {
    var colors: [Color] { labelColors.map(Color.init) }
    var isOver: Bool { phase == .finished || phase == .failed }
}

private extension Color {
    static let refineNight = Color(red: 0.07, green: 0.03, blue: 0.16)
    static let refineAmber = Color(red: 1.0, green: 0.64, blue: 0.30)
    /// The spectrogram palette, from the loud lows to the quiet highs.
    static let spectrum = [refineAmber, Color(red: 0.95, green: 0.33, blue: 0.42), Color(red: 0.70, green: 0.17, blue: 0.62), Color(red: 0.42, green: 0.19, blue: 0.82)]
}

// MARK: - Lock Screen

private struct LockScreenView: View {
    var state: RestorationActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ActivityVinyl(colors: state.colors, fraction: state.fraction)
                    .frame(width: 48, height: 48)
                TrackTitle(state: state)
                Spacer(minLength: 8)
                ProgressBadge(phase: state.phase, fraction: state.fraction)
                    .font(.title2.weight(.semibold))
            }
            SpectrumProgress(phase: state.phase, fraction: state.fraction)
                .frame(height: 34)
            StatusLine(state: state)
        }
        .padding(16)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Pieces

/// The track being restored, then what became of the queue when it held several.
private struct TrackTitle: View {
    var state: RestorationActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if state.isOver, state.total > 1 {
                Group {
                    if state.failed < state.total {
                        Text("\(state.total - state.failed) morceaux restaurés")
                    } else {
                        Text("Aucun morceau restauré")
                    }
                }
                .font(.headline)
                if state.failed > 0 {
                    Text("\(state.failed) échecs")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(state.title)
                    .font(.headline)
                Text(state.artist ?? String(localized: "Artiste inconnu"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ProgressBadge: View {
    var phase: RestorationActivityAttributes.ContentState.Phase
    var fraction: Double

    var body: some View {
        switch phase {
        case .restoring:
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText(value: fraction))
        case .paused:
            Image(systemName: "pause.circle.fill")
                .foregroundStyle(.secondary)
                .accessibilityLabel("En pause")
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.refineAmber)
                .accessibilityLabel("Terminé")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .accessibilityLabel("Échec")
        }
    }
}

/// What is being done, and to which track of the queue.
private struct StatusLine: View {
    var state: RestorationActivityAttributes.ContentState

    var body: some View {
        HStack {
            label
            if state.total > 1, !state.isOver {
                Spacer(minLength: 8)
                Text("\(state.place) sur \(state.total)")
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder private var label: some View {
        switch (state.phase, state.stage, state.engine) {
        case (.restoring, .engine, .apollo):
            Label("Restauration par l'IA Apollo", systemImage: "brain")
        case (.restoring, .engine, .signal):
            Label("Reconstruction des aigus", systemImage: "wand.and.sparkles")
        case (.restoring, .engine, .enhancementsOnly):
            Label("Lecture du morceau", systemImage: "waveform")
        case (.restoring, .finishing, _):
            Label("Réparations, mix et master", systemImage: "slider.horizontal.3")
        case (.paused, _, _):
            Label("En pause · rouvrez Refine pour continuer", systemImage: "pause.circle")
        case (.finished, _, _):
            if state.total > 1 {
                Label("Prêts à écouter", systemImage: "sparkles")
            } else {
                Label("Restauré · prêt à écouter", systemImage: "sparkles")
            }
        case (.failed, _, _):
            Label("La restauration a échoué", systemImage: "exclamationmark.triangle")
        }
    }
}

/// The track's record, its label in the cover's colours. The print on the label turns as the work advances.
private struct ActivityVinyl: View {
    var colors: [Color]
    var fraction: Double

    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            ZStack {
                Circle()
                    .fill(EllipticalGradient(
                        colors: [Color(white: 0.18), Color(white: 0.04)], startRadiusFraction: 0.15, endRadiusFraction: 0.5))
                ForEach([0.6, 0.72, 0.84], id: \.self) { groove in
                    Circle()
                        .stroke(.white.opacity(0.09), lineWidth: max(0.5, size * 0.012))
                        .frame(width: size * groove, height: size * groove)
                }
                Circle()
                    .stroke(.white.opacity(0.18), lineWidth: 0.5)
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    Circle()
                        .trim(from: 0.58, to: 0.9)
                        .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: max(1, size * 0.035), lineCap: .round))
                        .padding(size * 0.08)
                }
                .frame(width: size * 0.44, height: size * 0.44)
                .rotationEffect(.degrees(fraction * 1_080))
                Circle()
                    .fill(Color(white: 0.03))
                    .frame(width: max(2, size * 0.07), height: max(2, size * 0.07))
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// A spectrum of the track rebuilt from left to right: the lows first, the restored highs last.
private struct SpectrumProgress: View {
    var phase: RestorationActivityAttributes.ContentState.Phase
    var fraction: Double

    /// Bar heights shaped like a music spectrum: strong lows, then a slow slope towards the highs.
    private static let levels: [Double] = [
        0.52, 0.8, 0.96, 1, 0.86, 0.93, 0.78, 0.84, 0.7, 0.76, 0.64, 0.69, 0.58, 0.62, 0.53,
        0.57, 0.49, 0.52, 0.45, 0.47, 0.41, 0.44, 0.38, 0.4, 0.35, 0.37, 0.32, 0.33, 0.29, 0.27,
    ]

    /// How much of each bar is lit: whole bars behind the progress, a partial one at the front.
    private func light(_ index: Int) -> Double {
        let progress = phase == .finished ? 1 : fraction
        return min(max(progress * Double(Self.levels.count) - Double(index), 0), 1)
    }

    private var litStyle: AnyShapeStyle {
        switch phase {
        case .restoring, .finished:
            AnyShapeStyle(LinearGradient(colors: Color.spectrum, startPoint: .bottom, endPoint: .top))
        case .paused:
            AnyShapeStyle(.white.opacity(0.5))
        case .failed:
            AnyShapeStyle(.yellow.opacity(0.6))
        }
    }

    private func bars(lit: Bool) -> some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Self.levels.indices, id: \.self) { index in
                    Capsule()
                        .fill(.white)
                        .opacity(lit ? light(index) : 1)
                        .frame(height: max(4, proxy.size.height * Self.levels[index]))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    var body: some View {
        // One gradient across the whole field, so a bar's colour follows its height like on a spectrogram.
        ZStack {
            bars(lit: false)
                .opacity(0.16)
            Rectangle()
                .fill(litStyle)
                .mask { bars(lit: true) }
        }
        .accessibilityElement()
        .accessibilityLabel("Progression")
        .accessibilityValue(Text(phase == .finished ? 1 : fraction, format: .percent.precision(.fractionLength(0))))
    }
}

// MARK: - Previews

private extension RestorationActivityAttributes.ContentState {
    static func preview(
        _ phase: Phase, _ fraction: Double, stage: Stage = .engine, place: Int = 1, of total: Int = 1, failed: Int = 0
    ) -> Self {
        Self(
            phase: phase, stage: stage, fraction: fraction, place: place, total: total, failed: failed,
            title: "Golden Hour", artist: "Les Synthes", engine: .apollo,
            labelColors: [Color(red: 0.98, green: 0.6, blue: 0.3), Color(red: 0.2, green: 0.45, blue: 0.55)]
                .map { $0.resolve(in: EnvironmentValues()) })
    }
}

#Preview("Écran verrouillé", as: .content, using: RestorationActivityAttributes()) {
    RestorationLiveActivity()
} contentStates: {
    RestorationActivityAttributes.ContentState.preview(.restoring, 0.42)
    RestorationActivityAttributes.ContentState.preview(.restoring, 0.91, stage: .finishing, place: 3, of: 20)
    RestorationActivityAttributes.ContentState.preview(.paused, 0.6, place: 3, of: 20)
    RestorationActivityAttributes.ContentState.preview(.finished, 1, stage: .finishing)
    RestorationActivityAttributes.ContentState.preview(.finished, 1, stage: .finishing, of: 20, failed: 2)
}

#Preview("Île dynamique", as: .dynamicIsland(.expanded), using: RestorationActivityAttributes()) {
    RestorationLiveActivity()
} contentStates: {
    RestorationActivityAttributes.ContentState.preview(.restoring, 0.42, place: 3, of: 20)
}
