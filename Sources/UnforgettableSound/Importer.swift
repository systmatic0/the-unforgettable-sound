import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import iTunesLibrary

/// Reads songs from disk into Track records.
enum Importer {
    static let audioExts: Set<String> = ["mp3", "m4a", "m4b", "aac", "mp4", "flac", "wav", "aif", "aiff", "caf"]

    /// All audio files in the given files/folders (folders are searched recursively).
    static func collectFiles(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if !isDir.boolValue {
                if audioExts.contains(u.pathExtension.lowercased()) { out.append(u) }
                continue
            }
            let e = fm.enumerator(at: u, includingPropertiesForKeys: [.isDirectoryKey],
                                  options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let f = e?.nextObject() as? URL {
                let name = f.lastPathComponent
                if name.hasPrefix("$") || name.hasSuffix(".musiclibrary") {   // $RECYCLE.BIN, Music app library
                    e?.skipDescendants()
                    continue
                }
                if audioExts.contains(f.pathExtension.lowercased()) { out.append(f) }
            }
        }
        return out
    }

    static func readTrack(_ url: URL) async -> Track {
        var title: String?, artist: String?, albumArtist: String?, album: String?, genre: String?
        var trackNo: Int?, discNo: Int?, year: Int?
        var duration = 0.0

        let asset = AVURLAsset(url: url)
        if let (d, items) = try? await asset.load(.duration, .metadata) {
            duration = d.seconds.isFinite ? d.seconds : 0
            for item in items {
                guard let field = field(of: item) else { continue }
                switch field {
                case "title": if title == nil { title = await string(item) }
                case "artist": if artist == nil { artist = await string(item) }
                case "album": if album == nil { album = await string(item) }
                case "albumartist": if albumArtist == nil { albumArtist = await string(item) }
                case "genre": if genre == nil { genre = cleanGenre(await string(item)) }
                case "track": if trackNo == nil { trackNo = await number(item) }
                case "disc": if discNo == nil { discNo = await number(item) }
                case "year": if year == nil { year = findYear(await string(item)) }
                default: break
                }
            }
        }

        // Fall back to the file and folder names: Artist/Album (Year)/01 Title.mp3
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var nameTitle = base
        if let m = base.firstMatch(of: /^(\d{1,3})[\s.\-_]+(.+)$/) {
            if trackNo == nil { trackNo = Int(m.1) }
            nameTitle = String(m.2)
        }
        if let a = artist, nameTitle.hasPrefix(a + " - ") { nameTitle = String(nameTitle.dropFirst(a.count + 3)) }
        var folderAlbum = dir.lastPathComponent
        if let m = folderAlbum.firstMatch(of: /^(.*?)\s*[\(\[]((?:19|20)\d\d)[\)\]]\s*$/) {
            folderAlbum = String(m.1)
            if year == nil { year = Int(m.2) }
        }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        func clean(_ s: String?) -> String? {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
        return Track(
            id: UUID().uuidString,
            path: Track.storedPath(url),
            title: clean(title) ?? nameTitle,
            artist: clean(artist) ?? clean(albumArtist) ?? dir.deletingLastPathComponent().lastPathComponent,
            albumArtist: clean(albumArtist),
            album: clean(album) ?? folderAlbum,
            trackNumber: trackNo,
            discNumber: discNo,
            year: year,
            genre: clean(genre),
            duration: duration,
            fileSize: Int64(size),
            addedAt: Date())
    }

    // MARK: Tag helpers

    private static func field(of item: AVMetadataItem) -> String? {
        if let id = item.identifier {
            switch id {
            case .commonIdentifierTitle, .id3MetadataTitleDescription, .iTunesMetadataSongName,
                 .quickTimeMetadataTitle: return "title"
            case .commonIdentifierArtist, .id3MetadataLeadPerformer, .iTunesMetadataArtist,
                 .quickTimeMetadataArtist: return "artist"
            case .commonIdentifierAlbumName, .id3MetadataAlbumTitle, .iTunesMetadataAlbum,
                 .quickTimeMetadataAlbum: return "album"
            case .id3MetadataBand, .iTunesMetadataAlbumArtist: return "albumartist"
            case .id3MetadataTrackNumber, .iTunesMetadataTrackNumber: return "track"
            case .id3MetadataPartOfASet, .iTunesMetadataDiscNumber: return "disc"
            case .id3MetadataYear, .id3MetadataRecordingTime, .id3MetadataReleaseTime,
                 .iTunesMetadataReleaseDate, .commonIdentifierCreationDate: return "year"
            case .id3MetadataContentType, .iTunesMetadataUserGenre, .quickTimeMetadataGenre: return "genre"
            default: break
            }
        }
        // Vorbis comments (FLAC) and other formats: match the raw tag name.
        let raw = ((item.key as? String) ?? item.identifier?.rawValue ?? "").uppercased()
        switch raw.split(separator: "/").last.map(String.init) ?? raw {
        case "TITLE": return "title"
        case "ARTIST": return "artist"
        case "ALBUM": return "album"
        case "ALBUMARTIST", "ALBUM ARTIST": return "albumartist"
        case "TRACKNUMBER": return "track"
        case "DISCNUMBER": return "disc"
        case "DATE", "YEAR": return "year"
        case "GENRE": return "genre"
        default: return nil
        }
    }

    private static func string(_ item: AVMetadataItem) async -> String? {
        if let s = try? await item.load(.stringValue) { return s }
        if let n = try? await item.load(.numberValue) { return n.stringValue }
        return nil
    }

    private static func number(_ item: AVMetadataItem) async -> Int? {
        // iTunes "trkn"/"disk" atoms: binary, bytes 2-3 are the number.
        if let id = item.identifier, id == .iTunesMetadataTrackNumber || id == .iTunesMetadataDiscNumber,
           let d = try? await item.load(.dataValue), d.count >= 4 {
            let b = [UInt8](d)
            let n = Int(b[2]) << 8 | Int(b[3])
            return n > 0 ? n : nil
        }
        if let s = try? await item.load(.stringValue),
           let m = s.firstMatch(of: /^\s*(\d+)/), let n = Int(m.1), n > 0 { return n }
        if let n = try? await item.load(.numberValue), n.intValue > 0 { return n.intValue }
        return nil
    }

    private static func findYear(_ s: String?) -> Int? {
        guard let s, let m = s.firstMatch(of: /(19|20)\d\d/) else { return nil }
        return Int(m.0)
    }

    /// ID3 genres are sometimes "(17)" or "(17)Rock"; keep only text.
    private static func cleanGenre(_ s: String?) -> String? {
        guard var s else { return nil }
        s = s.replacing(/^\(\d+\)/, with: "")
        return s.isEmpty || s.allSatisfy(\.isNumber) ? nil : s
    }
}

/// Album covers: embedded artwork from the first song that has it, else an
/// image in the album folder (cover.jpg, folder.jpg, …). Saved as a 600px
/// JPEG in Library/Artwork so other Macs get it without the audio files.
enum Artwork {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var missing = Set<String>()

    static func forget(_ albumID: String) {
        lock.withLock { _ = missing.remove(albumID) }
    }

    static func load(albumID: String, songs: [URL], cacheDir: URL) async -> Data? {
        let cached = cacheDir.appendingPathComponent("\(albumID).jpg")
        if let d = try? Data(contentsOf: cached) { return d }
        let known = lock.withLock { missing.contains(albumID) }
        if known { return nil }

        guard let src = await source(songs), let jpeg = thumbnail(src, size: 600) else {
            lock.withLock { _ = missing.insert(albumID) }
            return nil
        }
        try? jpeg.write(to: cached, options: .atomic)
        return jpeg
    }

    /// The cover as large as it is (up to 3000px), for viewing it on its own; not kept.
    static func full(songs: [URL]) async -> Data? {
        guard let src = await source(songs) else { return nil }
        return thumbnail(src, size: 3000)
    }

    /// The picture itself: embedded in the first songs, else from the album folder.
    private static func source(_ songs: [URL]) async -> Data? {
        var source: Data?
        let fm = FileManager.default
        for u in songs.prefix(4) where fm.fileExists(atPath: u.path) {
            let asset = AVURLAsset(url: u)
            guard let items = try? await asset.load(.metadata) else { continue }
            for i in items where i.commonKey == .commonKeyArtwork || i.identifier == .id3MetadataAttachedPicture
                || i.identifier == .iTunesMetadataCoverArt {
                if let d = try? await i.load(.dataValue), !d.isEmpty { source = d; break }
            }
            if source != nil { break }
        }
        if source == nil, let first = songs.first(where: { fm.fileExists(atPath: $0.path) }) {
            source = folderImage(first.deletingLastPathComponent())
        }
        return source
    }

    private static func folderImage(_ dir: URL) -> Data? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let images = names.filter { ["jpg", "jpeg", "png"].contains(($0 as NSString).pathExtension.lowercased()) }
        func score(_ n: String) -> Int {
            let l = n.lowercased()
            for (i, k) in ["cover", "folder", "front", "album"].enumerated() where l.contains(k) { return i }
            return l.contains("back") ? 9 : 5
        }
        guard let best = images.min(by: { score($0) < score($1) }) else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent(best))
    }

    static func thumbnail(_ data: Data, size: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: size,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
        else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
}

/// Read-only access to the Apple Music library: play counts and playlists.
enum AppleMusic {
    struct Item { let path: String; let plays: Int; let lastPlayed: Date?; let added: Date? }
    struct List { let name: String; let paths: [String] }

    static func read() throws -> (items: [Item], playlists: [List]) {
        let lib = try ITLibrary(apiVersion: "1.0")
        let items = lib.allMediaItems.compactMap { i -> Item? in
            guard i.mediaKind == .kindSong, let loc = i.location, loc.isFileURL else { return nil }
            return Item(path: loc.path, plays: i.playCount, lastPlayed: i.lastPlayedDate, added: i.addedDate)
        }
        let lists = lib.allPlaylists
            .filter { !$0.isMaster && $0.distinguishedKind == .kindNone && $0.kind == .regular && !$0.items.isEmpty }
            .map { List(name: $0.name, paths: $0.items.compactMap { $0.location?.path }) }
        return (items, lists)
    }
}
