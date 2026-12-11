import SwiftUI

struct VerdictCard: View {
    var analysis: AudioAnalysis
    var restoredAnalysis: AudioAnalysis?
    var restoredEngine: String?
    var notes: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(analysis.verdict.title, systemImage: analysis.verdict.systemImage)
                        .font(.headline)
                        .foregroundStyle(tint)
                        .symbolRenderingMode(.hierarchical)
                    Text(explanation)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Gauge(value: analysis.fidelity) {
                    Text("kHz")
                } currentValueLabel: {
                    Text((analysis.cutoffFrequency / 1000).formatted(.number.precision(.fractionLength(0))))
                }
                .gaugeStyle(.accessoryCircular)
                .tint(Gradient(colors: [.red, .orange, .yellow, .green]))
                .accessibilityLabel("Bande passante intacte")
                .accessibilityValue(analysis.fidelity.formatted(.percent.precision(.fractionLength(0))))
            }

            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Fact(title: "Format", value: analysis.codec.displayName)
                    Fact(title: "Débit", value: analysis.declaredBitrate.map { "\($0) kbps" } ?? "—")
                }
                GridRow {
                    Fact(title: "Coupure", value: analysis.cutoffFrequency.kilohertz)
                    Fact(title: "Source estimée", value: analysis.estimatedBitrate.map { "≈ \($0) kbps" } ?? String(localized: "Sans perte"))
                }
                GridRow {
                    Fact(title: "Stéréo", value: stereoDescription)
                    Fact(title: "Saturation", value: analysis.isClipped ? String(localized: "Détectée") : String(localized: "Aucune"))
                }
                if analysis.tonal != nil || analysis.loudness != nil {
                    GridRow {
                        Fact(title: "Tonalité", value: analysis.tonal?.title ?? "—")
                        Fact(title: "Dynamique", value: analysis.loudness?.title ?? "—")
                    }
                }
            }

            if let restoredAnalysis {
                Divider()
                Label {
                    Text(afterRestoration(restoredAnalysis))
                } icon: {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.tint)
                }
                .font(.subheadline)

                ForEach(notes, id: \.self) { note in
                    Label(note, systemImage: "checkmark")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }

    private func afterRestoration(_ restored: AudioAnalysis) -> String {
        let engine = restoredEngine.map { " (\($0))" } ?? ""
        let format = restored.codec == .aac
            ? String(localized: "AAC 256 kbps") : String(localized: "16 bits · 44,1 kHz")
        return String(localized: "Après Refine\(engine) : \(spectrumSummary(restored)), en \(format).")
    }

    private func spectrumSummary(_ restored: AudioAnalysis) -> String {
        restored.cutoffFrequency > analysis.cutoffFrequency + 500
            ? String(localized: "spectre étendu jusqu'à \(restored.cutoffFrequency.kilohertz)")
            : String(localized: "spectre d'origine conservé")
    }

    private var stereoDescription: String {
        guard let stereo = analysis.stereo else { return "—" }
        switch stereo.kind {
        case .mono: return String(localized: "Mono")
        case .intact: return String(localized: "Intacte")
        case .collapsed: return stereo.collapseFrequency.map { String(localized: "Resserrée > \($0.kilohertz)") } ?? String(localized: "Resserrée")
        }
    }

    private var tint: Color {
        switch analysis.verdict {
        case .authenticLossless: .green
        case .transparentLossy: .teal
        case .fakeLossless: .orange
        case .lossy: .pink
        }
    }

    private var explanation: String {
        let cutoff = analysis.cutoffFrequency.kilohertz
        let source = analysis.estimatedBitrate.map { "≈ \($0) kbps" } ?? String(localized: "compressée")
        switch analysis.verdict {
        case .authenticLossless:
            return String(localized: "Le spectre s'étend jusqu'à \(cutoff) : ce fichier n'a jamais été compressé avec perte.")
        case .fakeLossless:
            return String(localized: "Malgré son format sans perte, tout est coupé au-dessus de \(cutoff) : c'est une source \(source) convertie.")
        case .transparentLossy:
            return String(localized: "La coupure à \(cutoff) est presque inaudible. La restauration aura un effet subtil.")
        case .lossy:
            return String(localized: "La compression a supprimé tout ce qui dépasse \(cutoff) (source \(source)). Refine peut reconstruire ces aigus.")
        }
    }
}

extension TonalProfile {
    /// "Chargée en grave · brillante"
    var title: String {
        let words = issues.map { issue in
            switch issue {
            case .dull: String(localized: "sourde")
            case .bright: String(localized: "brillante")
            case .heavyBass: String(localized: "chargée en grave")
            case .thinBass: String(localized: "maigre")
            case .muddy: String(localized: "bas-médium chargé")
            }
        }
        guard let first = words.first else { return String(localized: "Équilibrée") }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst()).joined(separator: " · ")
    }
}

extension LoudnessProfile {
    /// "Écrasée · −8,1 LUFS"
    var title: String {
        let level = "\(integrated.formatted(.number.precision(.fractionLength(1)))) LUFS"
        switch kind {
        case .squashed: return String(localized: "Écrasée · \(level)")
        case .natural: return String(localized: "Naturelle · \(level)")
        case .weak: return String(localized: "Faible · \(level)")
        }
    }
}

private struct Fact: View {
    var title: LocalizedStringKey
    var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.fill.tertiary, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
