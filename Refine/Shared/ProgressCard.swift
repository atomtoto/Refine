import SwiftUI

/// Work that takes a while: what is being done, how far it is, and a way out.
struct ProgressCard: View {
    var title: String
    var systemImage: String
    var fraction: Double
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ProgressView(value: fraction) {
                Label(title, systemImage: systemImage)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.pulse)
            } currentValueLabel: {
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
            }
            Button("Annuler", role: .cancel, action: onCancel)
                .buttonStyle(.glass)
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}
