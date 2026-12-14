import SwiftData
import SwiftUI

@main
struct RefineApp: App {
    @State private var processor = TrackProcessor()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(processor)
        }
        #if os(macOS)
        // The library and the track page need room: a Mac window opens at a size that shows both.
        .defaultSize(width: 1_080, height: 760)
        #endif
        .modelContainer(for: Track.self)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: processor.didEnterBackground()
            case .active: processor.didBecomeActive()
            default: break
            }
        }

        #if os(macOS)
        // What an iPhone reaches from Refine's toolbar lives in the Mac's Settings window, under ⌘,.
        Settings {
            SettingsView()
        }
        #endif
    }
}
