import SwiftUI

#if os(macOS)
/// The iPhone's bar title placement, as much of it as the views name.
enum BarTitle { case inline }
#endif

/// The few places where a SwiftUI modifier only exists on one of the two platforms.
extension View {
    /// A sheet title stays inline on the iPhone; a Mac sheet has no bar to place it in, and the call does nothing.
    #if os(iOS)
    func platformTitleDisplayMode(_ mode: NavigationBarItem.TitleDisplayMode) -> some View {
        navigationBarTitleDisplayMode(mode)
    }
    #else
    // The Mac has no `NavigationBarItem`: a same-named case lets the call sites read the same on both platforms.
    func platformTitleDisplayMode(_ mode: BarTitle) -> some View { self }
    #endif

    /// A Mac sheet takes the size of its form; an iPhone sheet opens half-height, and can be dragged taller.
    @ViewBuilder func platformSheetSizing() -> some View {
        #if os(iOS)
        presentationDetents([.medium, .large])
        #else
        frame(minWidth: 480, minHeight: 560)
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
