import AtomShared
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var icon: AppIcon = AppIcon.current
    @State private var iconError: String?
    /// The size of the icon previews, scaled with the text like in the other apps.
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 40
    /// From iOS 26, the grouped list rows have a 26 pt continuous corner, but the inline
    /// picker rows inset their content by 12 pt only. The row content pads the rest of the
    /// corner radius minus the icon's own corner radius, so the end of the icon's rounding
    /// aligns with the end of the row's rounding, keeping the label's gap to its name.
    private var appIconLeadingPadding: CGFloat {
        guard #available(iOS 26, *) else { return 0 }
        let rowCornerRadius: CGFloat = 26
        let pickerRowInset: CGFloat = 12
        return max(0, rowCornerRadius - pickerRowInset - iconSize * 0.225)
    }

    /// The system shows its own confirmation when the icon changes.
    private var iconSelection: Binding<AppIcon> {
        Binding {
            icon
        } set: { choice in
            let previous = icon
            icon = choice
            updateIcon(restoring: previous)
        }
    }

    /// Gives the app the icon of the chosen style, unless it already has it.
    /// A refused change puts the style back when `previous` is given.
    private func updateIcon(restoring previous: AppIcon? = nil) {
        guard AppIcon.supportsAlternateIcons, AppIcon.current != icon else { return }
        iconError = nil
        Task {
            do {
                try await AppIcon.apply(icon)
            } catch {
                if let previous { icon = previous }
                iconError = String(localized: "L'icône n'a pas pu être changée.")
            }
        }
    }

    var body: some View {
        #if os(macOS)
        // A Mac settings window shows its panes, picked from the window's toolbar: there is no sheet title to place,
        // no close button to add, and no alternate icon to choose.
        TabView {
            FeedbackView()
                .formStyle(.grouped)
                .tabItem { Label("Commentaires", systemImage: "text.bubble") }
            AboutMeView()
                .formStyle(.grouped)
                .tabItem { Label("À propos", systemImage: "person.crop.circle") }
            SupportView()
                .formStyle(.grouped)
                .tabItem { Label("Soutenir Refine", systemImage: "heart") }
        }
        .frame(minWidth: 500, minHeight: 560)
        #else
        NavigationStack {
            Form {
                // Alternate app icons are an iOS feature: a Mac app keeps the icon it was built with.
                Section {
                    Picker("Icône de l'app", selection: iconSelection) {
                        ForEach(AppIcon.allCases) { choice in
                            Label {
                                Text(choice.title)
                            } icon: {
                                AppIconPreview(Image(choice.preview), size: iconSize)
                            }
                            .padding(.leading, appIconLeadingPadding)
                            .tag(choice)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Icône de l'app")
                } footer: {
                    if let iconError {
                        Text(iconError).foregroundStyle(.red)
                    }
                }
                .disabled(!AppIcon.supportsAlternateIcons)

                Section {
                    NavigationLink {
                        FeedbackView()
                    } label: {
                        Label("Envoyer un commentaire", systemImage: "text.bubble")
                    }
                } header: {
                    Text("Commentaires")
                } footer: {
                    Text("Un bug, une idée, un mot gentil — depuis le formulaire, une issue GitHub ou un e-mail.")
                }

                Section("À propos") {
                    NavigationLink {
                        AboutMeView()
                    } label: {
                        Label("À propos de moi", systemImage: "person.crop.circle")
                    }
                    NavigationLink {
                        SupportView()
                    } label: {
                        Label("Soutenir Refine", systemImage: "heart")
                    }
                    Link(destination: AppLinks.privacyPolicy) {
                        Label("Politique de confidentialité", systemImage: "hand.raised")
                    }
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK", systemImage: "checkmark", role: .confirm) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        #endif
    }
}

#Preview {
    SettingsView()
}
