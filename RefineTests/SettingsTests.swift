import Foundation
import Testing
@testable import Refine

struct SettingsTests {
    @Test func lastSettingsAreRemembered() throws {
        let suite = "SettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(RestorationSettings.lastUsed(in: defaults) == RestorationSettings())

        var settings = RestorationSettings()
        settings.engine = .signal
        settings.preset = .intense
        settings.vocalLevel = -3
        settings.exportFormat = .aac
        settings.saveAsLastUsed(in: defaults)
        #expect(RestorationSettings.lastUsed(in: defaults) == settings)
    }

    /// A track takes the last settings used until it is restored, then keeps the ones it was restored with.
    @Test func restoredTrackKeepsItsSettings() {
        let track = Track(title: "Test", originalFileName: "test.mp3")
        var settings = RestorationSettings.lastUsed()
        settings.vocalLevel = settings.vocalLevel == 3 ? -3 : 3
        track.settings = settings
        #expect(track.settings == .lastUsed())

        track.restoredFileName = "test.m4a"
        #expect(track.settings == settings)
    }
}
