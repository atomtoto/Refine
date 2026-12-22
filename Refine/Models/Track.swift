import Foundation
import OSLog
import SwiftData

@Model
final class Track {
    @Attribute(.unique) var id: UUID
    var title: String
    var artist: String?
    @Attribute(.externalStorage) var artworkData: Data?
    var thumbnailData: Data?
    var originalFileName: String
    var restoredFileName: String?
    var importedAt: Date
    var restoredAt: Date?
    /// Display name of the engine that produced the restored file.
    var restoredEngine: String?
    /// What the finishing stages did, one line each.
    var restorationNotes: String?
    var failureMessage: String?
    var analysisData: Data?
    var restoredAnalysisData: Data?
    var settingsData: Data?

    init(id: UUID = UUID(), title: String, originalFileName: String) {
        self.id = id
        self.title = title
        self.originalFileName = originalFileName
        self.importedAt = .now
    }
}

extension Track {
    var analysis: AudioAnalysis? {
        get { decode(AudioAnalysis.self, from: analysisData) }
        set { save(newValue, into: \.analysisData) }
    }

    var restoredAnalysis: AudioAnalysis? {
        get { decode(AudioAnalysis.self, from: restoredAnalysisData) }
        set { save(newValue, into: \.restoredAnalysisData) }
    }

    /// A restored track keeps the settings it was restored with; until then, it follows the last ones used.
    var settings: RestorationSettings {
        get {
            guard isRestored else { return .lastUsed() }
            return decode(RestorationSettings.self, from: settingsData) ?? RestorationSettings()
        }
        set { save(newValue, into: \.settingsData) }
    }

    /// JSON blobs that can't be read or written are worth a line in the log: silently losing a track's
    /// settings or analysis would look like the app forgot them. A value that fails to encode leaves the
    /// stored one in place rather than erasing it.
    private func decode<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            TrackStorage.logger.error("Couldn't read a track's \(String(describing: type), privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func save<T: Encodable>(_ value: T?, into keyPath: ReferenceWritableKeyPath<Track, Data?>) {
        guard let value else {
            self[keyPath: keyPath] = nil
            return
        }
        do {
            self[keyPath: keyPath] = try JSONEncoder().encode(value)
        } catch {
            TrackStorage.logger.error("Couldn't save a track's \(String(describing: T.self), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    var directory: URL { TrackFiles.directory(for: id) }
    var originalURL: URL { directory.appending(path: originalFileName) }
    var restoredURL: URL? { restoredFileName.map { directory.appending(path: $0) } }
    var originalSpectrogramURL: URL { directory.appending(path: TrackFiles.originalSpectrogramName) }
    var restoredSpectrogramURL: URL { directory.appending(path: TrackFiles.restoredSpectrogramName) }
    var isRestored: Bool { restoredFileName != nil }
}

private enum TrackStorage {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Refine", category: "storage")
}
