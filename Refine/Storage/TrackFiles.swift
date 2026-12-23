import Foundation

/// On-disk layout: `Application Support/Tracks/<id>/` holds the original, the restored file and the spectrograms.
enum TrackFiles {
    static let originalSpectrogramName = "spectrum-original.png"
    static let restoredSpectrogramName = "spectrum-restored.png"

    static var root: URL {
        URL.applicationSupportDirectory.appending(path: "Tracks", directoryHint: .isDirectory)
    }

    static func directory(for id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Copies an imported file into the track's folder and returns the stored file name.
    static func importFile(at source: URL, id: UUID) throws -> String {
        let directory = directory(for: id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = source.pathExtension.isEmpty ? "audio" : source.pathExtension.lowercased()
        let name = "original.\(ext)"
        try FileManager.default.copyItem(at: source, to: directory.appending(path: name))
        return name
    }

    static func removeFiles(for id: UUID) {
        try? FileManager.default.removeItem(at: directory(for: id))
    }

    /// Deletes the working files a restoration leaves behind when the app quits mid-way.
    static func removeLeftovers(for id: UUID) {
        let directory = directory(for: id)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return }
        for name in names where name.hasPrefix("restoring.") || name.hasSuffix(".pass1.caf") {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    /// Copies made for an export live here until they are saved or shared.
    private static var exports: URL {
        URL.temporaryDirectory.appending(path: "Exports", directoryHint: .isDirectory)
    }

    /// Where to write a copy made for an export, under the very name it will be shared with.
    static func newExport(named name: String) throws -> URL {
        let folder = exports.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    /// Copies a dropped file under its own name, the title of a track without tags. It waits for its import next to
    /// the exports, so that the next launch deletes it if this one quits before.
    static func copyDroppedFile(at source: URL) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let copy = try newExport(named: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        // A file locked in the Finder gives a locked copy, which nothing could delete.
        try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: copy.path(percentEncoded: false))
        return copy
    }

    /// Deletes the copies made for the exports of a previous launch.
    static func removeExports() {
        try? FileManager.default.removeItem(at: exports)
    }

    /// A file name safe for sharing, e.g. "Artist – Title (Refine).m4a".
    static func exportName(title: String, artist: String?, note: String = "Refine", fileExtension: String) -> String {
        let base = [artist, title].compactMap { $0 }.joined(separator: " – ")
        let safe = base.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        return "\(safe.prefix(120)) (\(note)).\(fileExtension)"
    }
}
