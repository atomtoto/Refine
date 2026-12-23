import AVFoundation
import Testing
import UniformTypeIdentifiers
@testable import Refine

struct TagTests {
    /// What both fixtures say. ffmpeg wrote them, so Refine isn't only reading itself.
    private static let texts: [SongTags.Field: String] = [
        .title: "Été à Kyōto", .artist: "L'Atelier & Cie", .album: "Nuits blanches", .albumArtist: "Collectif",
        .composer: "A. Compositeur", .genre: "Electronic", .date: "1998", .track: "3/12", .disc: "1/2",
    ]

    @Test(arguments: ["mp3", "flac"])
    func readsTheTagsOfTheOriginal(fileExtension: String) async throws {
        let tags = await SongTags.read(from: AVURLAsset(url: try Self.fixture(fileExtension)))
        #expect(tags.texts == Self.texts)
        // The system doesn't give the cover of a FLAC.
        #expect((tags.cover != nil) == (fileExtension == "mp3"))
    }

    @Test(arguments: [RestorationSettings.ExportFormat.alac, .aac, .wav])
    func exportsTakeTheTagsAndKeepTheSound(format: RestorationSettings.ExportFormat) async throws {
        let song = try Self.write(format)
        let export = SongExport(file: song, original: try Self.fixture("mp3"), title: "Kyōto", artist: "Atelier")
        let before = try Data(contentsOf: song)
        let copy = await export.tagged()

        #expect(copy != song)
        #expect(copy.lastPathComponent == song.lastPathComponent)
        #expect(try Data(contentsOf: song) == before, "The library's file stays as it is")
        #expect(try Self.samples(of: copy) == Self.samples(of: song))

        // The title and the artist are the ones Refine shows, the rest comes from the original.
        var expected = await SongTags.read(from: AVURLAsset(url: export.original))
        expected.texts[.title] = "Kyōto"
        expected.texts[.artist] = "Atelier"
        #expect(await SongTags.read(from: AVURLAsset(url: copy)) == expected)

        // And Refine recognises the song when it comes back.
        let metadata = await TrackMetadata.load(from: copy)
        #expect(metadata.title == "Kyōto")
        #expect(metadata.artwork != nil)
    }

    @Test(arguments: [RestorationSettings.ExportFormat.alac, .wav])
    func anOriginalWithoutTagsStillGivesATitle(format: RestorationSettings.ExportFormat) async throws {
        let song = try Self.write(format)
        let copy = await SongExport(file: song, original: song, title: "Démo", artist: nil).tagged()
        #expect(await SongTags.read(from: AVURLAsset(url: copy)) == SongTags(texts: [.title: "Démo"]))
    }

    @Test(arguments: ["m4a", "wav"])
    func aSongThatCantBeTaggedLeavesAnyway(fileExtension: String) async throws {
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(fileExtension)")
        try Data("not a song".utf8).write(to: file)
        #expect(await SongExport(file: file, original: file, title: "Démo", artist: nil).tagged() == file)
    }

    @Test func coversOfOtherKindsBecomeJPEG() async throws {
        let song = try Self.write(.wav)
        let gif = try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAP8AAAAAACwAAAAAAQABAAACAkQBADs="))
        let tagged = song.deletingPathExtension().appendingPathExtension("gif.wav")
        try await SongTags(cover: gif).copy(song, to: tagged)
        let cover = try #require(await SongTags.read(from: AVURLAsset(url: tagged)).cover)
        #expect(cover.starts(with: [0xFF, 0xD8]))
    }

    #if os(iOS)
    @Test(arguments: [(RestorationSettings.ExportFormat.alac, UTType.mpeg4Audio), (.wav, .wav)])
    func theShareSheetGetsTheTaggedCopy(format: RestorationSettings.ExportFormat, type: UTType) async throws {
        let export = SongExport(file: try Self.write(format), original: try Self.fixture("mp3"), title: "Kyōto", artist: nil)
        let types = export.exportedContentTypes()
        #expect(types.count == 1)
        #expect(types.first?.conforms(to: type) == true)
        try await export.withExportedFile(contentType: types.first) { file in
            #expect(file.pathExtension == format.fileExtension)
            #expect(await SongTags.read(from: AVURLAsset(url: file)).texts[.album] == "Nuits blanches")
        }
    }
    #endif

    // MARK: - Fixtures

    private static func fixture(_ fileExtension: String) throws -> URL {
        try #require(Bundle(for: BundleToken.self).url(forResource: "tagged", withExtension: fileExtension))
    }

    /// Half a second of sound, as Refine writes it.
    private static func write(_ format: RestorationSettings.ExportFormat) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(format.fileExtension)")
        let samples = SignalFixtures.whiteNoise(seconds: 0.5).map { Int16($0 * 32_767) }
        let writer = try AudioWriter(url: url, format: format)
        try writer.write([samples, samples])
        writer.close()
        return url
    }

    private static func samples(of url: URL) throws -> [Float] {
        let reader = try AudioReader(url: url)
        var samples: [Float] = []
        while let block = try reader.read() { samples += block[0] }
        return samples
    }
}

private final class BundleToken {}
