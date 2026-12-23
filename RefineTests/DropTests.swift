import CoreTransferable
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Refine

struct DropTests {
    private func makeFile(named name: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    /// Hands a file over the way a drag does: the system only imports it if its type is one the drop takes.
    private func drop(_ url: URL, as type: UTType) async throws -> DroppedAudio {
        let provider = NSItemProvider()
        provider.registerFileRepresentation(for: type, visibility: .all, openInPlace: true) { completion in
            completion(url, false, nil)
            return nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadTransferable(type: DroppedAudio.self) { continuation.resume(with: $0) }
        }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    @MainActor @Test func dropTakesWhatTheImportButtonDoes() async throws {
        let url = try makeFile(named: "Song")
        for type in LibraryView.importableTypes {
            let dropped = try await drop(url, as: type)
            #expect(exists(dropped.url), "\(type.identifier)")
            dropped.discard()
        }
    }

    @Test(arguments: [UTType.pdf, .folder, .plainText, .image, .movie])
    func dropRefusesTheRest(type: UTType) async throws {
        let url = try makeFile(named: "Other")
        await #expect(throws: (any Error).self) { try await drop(url, as: type) }
    }

    /// The file received may be gone by the time it is imported, and its name is the title of a track without tags.
    /// The copy can always be deleted, even that of a file locked in the Finder.
    @Test(arguments: [false, true]) func droppedFileIsCopiedUnderItsName(locked: Bool) async throws {
        let url = try makeFile(named: "Été à la mer.mp3")
        let path = url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: path)
        let dropped = try await drop(url, as: .mp3)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: path)
        try FileManager.default.removeItem(at: url)
        #expect(dropped.url.lastPathComponent == "Été à la mer.mp3")
        #expect(try Data(contentsOf: dropped.url) == Data("Été à la mer.mp3".utf8))

        dropped.discard()
        #expect(!exists(dropped.url))
    }

    #if os(macOS)
    /// The import then fails on the file itself, and says why. That file isn't Refine's to delete.
    /// iOS doesn't even hand such a file over.
    @Test func unreadableFileIsLeftToTheImport() async throws {
        let url = try makeFile(named: "Unreadable.mp3")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path(percentEncoded: false))
        let dropped = try await drop(url, as: .mp3)
        #expect(dropped.url.lastPathComponent == "Unreadable.mp3")
        #expect(throws: (any Error).self) { try Data(contentsOf: dropped.url) }

        dropped.discard()
        #expect(exists(url))
    }
    #endif
}
