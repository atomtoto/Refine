import SwiftUI

/// Work that takes a while: what is being done, how far it is, and a way out.
struct ProgressCard: View {
    var title: String
    var systemImage: String
    /// `nil` until it starts.
    var fraction: Double?
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            if let fraction {
                ProgressView(value: fraction) {
                    Label(title, systemImage: systemImage)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.pulse)
                } currentValueLabel: {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit()
                }
            } else {
                Label(title, systemImage: systemImage)
                    .frame(maxWidth: .infinity)
            }
            Button("Annuler", role: .cancel, action: onCancel)
                .buttonStyle(.glass)
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}
