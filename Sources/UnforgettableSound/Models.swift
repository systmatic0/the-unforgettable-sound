import Foundation

let appName = "The Unforgettable Sound"

/// A test copy (first-run.sh makes one, with UTSProfile "test" in its Info.plist) runs beside
/// the real app and shares nothing with it: its own preferences and logins (its own bundle id),
/// its own folders (below), its library not in iCloud, no iPhone remote, its own test hook.
let isTestCopy = Bundle.main.object(forInfoDictionaryKey: "UTSProfile") as? String == "test"
/// The folder name for this copy's own files (Application Support, Caches).
let dataName = isTestCopy ? "The Unforgettable Sound Test" : appName

/// One song in the local library. Stored in Library/tracks.json (shared by all Macs).
struct Track: Codable {
    var id: String                 // stable UUID, never changes once imported
    var path: String               // "~/Music/…" when under the home folder, else absolute
    var title: String
    var artist: String
    var albumArtist: String?
    var album: String
    var trackNumber: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var duration: Double
    var fileSize: Int64
    var addedAt: Date
    var importedPlays: Int?        // play count carried over from Apple Music
    var importedLastPlayed: Date?

    /// Where the file was imported from.
    var originalURL: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
    /// The file to play: the original, or its copy in iCloud Drive's Music folder.
    var url: URL {
        let o = originalURL
        if FileManager.default.fileExists(atPath: o.path) { return o }
        return ICloudMusic.find(path) ?? o
    }
    /// Playable on this Mac (an iCloud copy counts, even before it's downloaded).
    var isAvailable: Bool { FileManager.default.fileExists(atPath: originalURL.path) || ICloudMusic.find(path) != nil }
    var albumID: String { Track.albumID(artist: albumArtist ?? artist, album: album) }

    /// Stable id for an album: hash of normalised album artist + album title.
    static func albumID(artist: String, album: String) -> String {
        let key = norm(artist) + "\u{1}" + norm(album)
        var h: UInt64 = 0xcbf2_9ce4_8422_2325          // FNV-1a
        for b in key.utf8 { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return String(h, radix: 16)
    }

    static func norm(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Paths under the home folder are stored as "~/…" so they survive a
    /// different user name on another Mac.
    static func storedPath(_ url: URL) -> String {
        let p = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
}

/// Playlist file: Library/playlists/<id>.json. One file per playlist, so two
/// Macs editing different playlists never conflict.
struct Playlist: Codable {
    var id: String
    var name: String
    var trackIDs: [String]
    var createdAt: Date
    var updatedAt: Date
}

/// One listen. Each Mac appends to its own Library/plays/<device>.jsonl, so
/// play counts merge without conflicts (count = imported + all events).
struct PlayEvent: Codable {
    var t: String                  // track id
    var at: Date                   // when the listen started
    var src: String                // "app" or "ipod"
}

struct TracksFile: Codable {
    var version = 1
    var tracks: [Track]
}
