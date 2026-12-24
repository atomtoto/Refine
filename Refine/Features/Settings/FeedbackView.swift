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

/// No donation in Refine: on the App Store, only In-App Purchase may collect one.
struct SupportView: View {
    var body: some View {
        AtomShared.SupportView(app: .refine)
    }
}

struct AboutMeView: View {
    var body: some View {
        AtomShared.AboutMeView(app: .refine) {
            FeedbackView()
        }
    }
}
