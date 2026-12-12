import AtomShared
import SwiftUI

/// What Refine fills in for the shared feedback form.
enum AppFeedback {
    static let formspreeEndpoint = URL(string: "https://formspree.io/f/myejeowz")!

    static var destination: FeedbackDestination {
        FeedbackDestination(
            formspreeEndpoint: formspreeEndpoint,
            supportEmail: "atom.dejonghe@ecomail.fr",
            githubRepository: "atomtoto/Refine",
            emailSubject: String(localized: "Commentaires Refine"),
            githubRepositoryIsPublic: true
        )
    }
}

struct FeedbackView: View {
    var body: some View {
        AtomShared.FeedbackView(destination: AppFeedback.destination)
    }
}

struct AboutMeView: View {
    var body: some View {
        AtomShared.AboutMeView(app: .refine) {
            FeedbackView()
        }
    }
}
