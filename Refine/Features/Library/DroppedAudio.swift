import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// An audio file dropped on the library, from the Finder, the Files app or any other app.
///
/// It only takes audio, which every type the import button offers conforms to: the system refuses anything else, such
/// as a PDF or a folder, while it is still being dragged.
struct DroppedAudio: Transferable {
    private let source: URL
    private let copy: URL?

    /// The file to import. One that couldn't be copied is left to the import, which says why.
    var url: URL { copy ?? source }

    static var transferRepresentation: some TransferRepresentation {
        // Read in place: on the Mac, a file the system fails to copy by itself would be left out without a word.
        FileRepresentation(importedContentType: .audio, shouldAttemptToOpenInPlace: true) { received in
            // What is received may be gone as soon as this closure returns.
            DroppedAudio(source: received.file, copy: try? TrackFiles.copyDroppedFile(at: received.file))
        }
    }

    /// Deletes the copy, once it is imported.
    func discard() {
        if let copy { try? FileManager.default.removeItem(at: copy) }
    }
}
