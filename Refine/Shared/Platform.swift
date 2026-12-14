import SwiftUI

/// The few places where a SwiftUI modifier only exists on one of the two platforms.
extension View {
    /// A bar title sits inline on the iPhone; a Mac navigation bar has no such placement, and the call does nothing.
    @ViewBuilder func platformInlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// A Mac sheet reads at the width of a form and scrolls its own height; an iPhone sheet opens half-height, and
    /// can be dragged taller.
    @ViewBuilder func platformSheetSizing() -> some View {
        #if os(iOS)
        presentationDetents([.medium, .large])
        #else
        frame(minWidth: 560, minHeight: 560)
        #endif
    }

    /// A sensory feedback has no meaning without a touch surface.
    @ViewBuilder func platformSensoryFeedback(_ feedback: SensoryFeedback, trigger: some Equatable) -> some View {
        #if os(iOS)
        sensoryFeedback(feedback, trigger: trigger)
        #else
        self
        #endif
    }

    /// A bar fixed to the bottom of the content needs its own breathing room over a Mac window's edge.
    func platformBottomBarInset() -> some View {
        #if os(macOS)
        padding(.top, 12)
        #else
        self
        #endif
    }
}
