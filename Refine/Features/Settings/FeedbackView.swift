import AtomShared
import SwiftUI

/// What Refine fills in for the shared feedback form. Until the app has a
/// Formspree form, the send button stays disabled and the form points to GitHub.
enum AppFeedback {
    static let destination = FeedbackDestination(
        supportEmail: "atom.dejonghe@ecomail.fr",
        githubRepository: "atomtoto/Refine",
        emailSubject: "Commentaires Refine",
        githubRepositoryIsPublic: true
    )
}

struct FeedbackView: View {
    var body: some View {
        AtomShared.FeedbackView(destination: AppFeedback.destination)
            .environment(\.locale, Locale(identifier: "fr"))
    }
}

struct AboutMeView: View {
    var body: some View {
        AtomShared.AboutMeView(app: .refine) {
            FeedbackView()
        }
            .environment(\.locale, Locale(identifier: "fr"))
    }
}
