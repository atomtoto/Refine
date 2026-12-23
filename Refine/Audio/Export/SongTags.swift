import AudioToolbox
import AVFoundation

/// What a file says about its song. Refine takes it from the original and writes it into the files it exports, so they
/// keep their name, their cover and their place in the album.
struct SongTags: Sendable, Equatable {
    enum Field: CaseIterable {
        case title, artist, album, albumArtist, composer, genre, date, track, disc

        /// What iTunes (M4A), ID3 (MP3, WAV, AIFF) and Vorbis comments (FLAC) call it.
        var names: (iTunes: AVMetadataIdentifier, id3: String, vorbis: String) {
            switch self {
            case .title: (.iTunesMetadataSongName, "TIT2", "TITLE")
            case .artist: (.iTunesMetadataArtist, "TPE1", "ARTIST")
            case .album: (.iTunesMetadataAlbum, "TALB", "ALBUM")
            case .albumArtist: (.iTunesMetadataAlbumArtist, "TPE2", "ALBUMARTIST")
            case .composer: (.iTunesMetadataComposer, "TCOM", "COMPOSER")
            case .genre: (.iTunesMetadataUserGenre, "TCON", "GENRE")
            case .date: (.iTunesMetadataReleaseDate, "TYER", "DATE")
            case .track: (.iTunesMetadataTrackNumber, "TRCK", "TRACKNUMBER")
            case .disc: (.iTunesMetadataDiscNumber, "TPOS", "DISCNUMBER")
            }
        }

        init?(_ identifier: AVMetadataIdentifier?) {
            guard let name = identifier?.rawValue else { return nil }
            // The latest version of ID3 has another name for the date.
            let field = name == "id3/TDRC" ? .date : Self.allCases.first {
                name == $0.names.iTunes.rawValue || name == "id3/\($0.names.id3)" || name == "vorb/\($0.names.vorbis)"
            }
            guard let field else { return nil }
            self = field
        }
    }

    /// Everything is text, even "3/12", the third track of twelve.
    var texts: [Field: String] = [:]
    /// A JPEG or a PNG.
    var cover: Data?

    @concurrent
    static func read(from asset: AVURLAsset) async -> SongTags {
        var tags = SongTags()
        for item in (try? await asset.load(.metadata)) ?? [] {
            if item.commonKey == .commonKeyArtwork {
                if tags.cover == nil { tags.cover = try? await item.load(.dataValue).flatMap(portable) }
            } else if let field = Field(item.identifier), tags.texts[field] == nil {
                tags.texts[field] = await text(of: item)
            }
        }
        return tags
    }

    /// Every player reads JPEG and PNG covers: the rare others become JPEG.
    private static func portable(_ cover: Data) -> Data? {
        cover.starts(with: [0xFF, 0xD8]) || cover.starts(with: [0x89, 0x50])
            ? cover : TrackMetadata.downsampled(cover, maxPixelSize: 1400)
    }

    private static func text(of item: AVMetadataItem) async -> String? {
        if let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            return text.isEmpty ? nil : text
        }
        // iTunes writes "3/12" as numbers of two bytes each, the first one unused.
        guard let bytes = try? await item.load(.dataValue).map(Array.init), bytes.count >= 6 else { return nil }
        let number = Int(bytes[2]) << 8 | Int(bytes[3]), total = Int(bytes[4]) << 8 | Int(bytes[5])
        guard number > 0 else { return nil }
        return total > 0 ? "\(number)/\(total)" : "\(number)"
    }

    /// Copies a file Refine made, an M4A or a WAV, and gives the copy these tags. The sound isn't encoded again.
    @concurrent
    func copy(_ file: URL, to destination: URL) async throws {
        if file.pathExtension == "wav" {
            try FileManager.default.copyItem(at: file, to: destination)
            try writeID3(intoWAV: destination)
        } else {
            guard let session = AVAssetExportSession(
                asset: AVURLAsset(url: file), presetName: AVAssetExportPresetPassthrough)
            else { throw CocoaError(.fileWriteUnknown) }
            session.metadata = iTunesItems
            // The description of the file stays ahead of the sound, for those who play it from the web.
            session.shouldOptimizeForNetworkUse = true
            try await session.export(to: destination, as: .m4a)
        }
    }

    // MARK: - M4A

    private var iTunesItems: [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            return item
        }
        let items = texts.compactMap { field, text in
            switch field {
            case .track: Self.numbers(text, size: 8).map { item(field.names.iTunes, $0 as NSData) }
            case .disc: Self.numbers(text, size: 6).map { item(field.names.iTunes, $0 as NSData) }
            default: item(field.names.iTunes, text as NSString)
            }
        }
        return items + [cover.map { item(.iTunesMetadataCoverArt, $0 as NSData) }].compactMap { $0 }
    }

    /// "3/12" the way iTunes writes it.
    private static func numbers(_ text: String, size: Int) -> Data? {
        let numbers = text.split(separator: "/").map { UInt16($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        guard let number = numbers.first, number > 0 else { return nil }
        let total = numbers.count > 1 ? numbers[1] : 0
        return Data([0, 0, UInt8(number >> 8), UInt8(number & 0xFF), UInt8(total >> 8), UInt8(total & 0xFF), 0, 0].prefix(size))
    }

    // MARK: - WAV

    /// AVFoundation writes no tags in a WAV, but it reads the ID3 of an MP3 there, as other players do.
    private func writeID3(intoWAV url: URL) throws {
        func check(_ status: OSStatus) throws {
            if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
        var file: AudioFileID?
        try check(AudioFileOpenURL(url as CFURL, .readWritePermission, kAudioFileWAVEType, &file))
        guard let file else { return }
        defer { AudioFileClose(file) }
        let chunk = "id3 ".utf8.reduce(0) { $0 << 8 | UInt32($1) }
        try check(id3.withUnsafeBytes { AudioFileSetUserData(file, chunk, 0, UInt32($0.count), $0.baseAddress!) })
    }

    /// The tag in version 2.3 of ID3, the one every reader knows.
    private var id3: Data {
        func frame(_ name: String, _ content: Data) -> Data {
            Data(name.utf8) + withUnsafeBytes(of: UInt32(content.count).bigEndian) { Data($0) } + [0, 0] + content
        }
        var frames = Data()
        for field in Field.allCases {
            guard let text = texts[field] else { continue }
            // This version only has room for a year.
            let content = field == .date ? String(text.prefix(4)) : text
            // 1 announces UTF-16, which starts by saying which byte comes first.
            frames += frame(field.names.id3, Data([1, 0xFF, 0xFE] + content.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }))
        }
        if let cover {
            let type = cover.starts(with: [0x89, 0x50]) ? "image/png" : "image/jpeg"
            // 3 is the front cover, between a type and a description that each end with a zero.
            frames += frame("APIC", Data([0] + type.utf8 + [0, 3, 0]) + cover)
        }
        // The size comes in four times 7 bits.
        let size = [21, 14, 7, 0].map { UInt8(frames.count >> $0 & 0x7F) }
        return Data("ID3".utf8) + [3, 0, 0] + size + frames
    }
}
