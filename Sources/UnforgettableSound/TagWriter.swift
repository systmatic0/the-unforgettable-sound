import AVFoundation
import Foundation

/// Writes song info (title, artist, …) into the audio file itself, so other
/// apps, iPods and a fresh import all see the edit.
///
///   MP3        ID3v2 (2.3 and 2.4 stay as they are; 2.2 is rewritten as 2.3),
///              plus the old ID3v1 tag at the end when there is one
///   FLAC       Vorbis comments
///   M4A, M4B   iTunes tags, through AVFoundation (the audio is copied as is)
///
/// Every other frame (cover art, lyrics, comments, ReplayGain, …) is kept.
/// The new file is written next to the old one and swapped in, so a failed
/// write never leaves a broken file.
enum TagWriter {
    enum Field: String, CaseIterable { case title, artist, albumArtist, album, track, disc, year, genre }
    /// New values; "" removes the tag.
    typealias Changes = [Field: String]

    enum Failure: LocalizedError {
        case unsupported(String), damaged(String)
        var errorDescription: String? {
            switch self {
            case .unsupported(let s): return "can't write tags to \(s) files"
            case .damaged(let s): return s
            }
        }
    }

    static let writable: Set<String> = ["mp3", "flac", "m4a", "m4b", "mp4"]
    static func canWrite(_ url: URL) -> Bool { writable.contains(url.pathExtension.lowercased()) }

    static func write(_ url: URL, _ changes: Changes) async throws {
        guard !changes.isEmpty else { return }
        switch url.pathExtension.lowercased() {
        case "mp3": try replace(url, with: try id3(Data(contentsOf: url), changes))
        case "flac": try replace(url, with: try flac(Data(contentsOf: url), changes))
        case "m4a", "m4b", "mp4": try await mp4(url, changes)
        default: throw Failure.unsupported(url.pathExtension.uppercased())
        }
    }

    /// Swaps in the new contents, keeping the file's dates, permissions and Finder info.
    private static func replace(_ url: URL, with data: Data) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).uts-tags")
        try data.write(to: tmp)
        do { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) }
        catch { try? FileManager.default.removeItem(at: tmp); throw error }
    }

    // MARK: ID3

    private struct Frame { var id: String; var flags: [UInt8]; var body: [UInt8] }

    private static func id3(_ data: Data, _ ch: Changes) throws -> Data {
        let b = [UInt8](data)
        var version: UInt8 = 3
        var frames: [Frame] = []
        var audio = 0                                      // where the audio starts
        if b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 {   // "ID3"
            let major = b[3], flags = b[5]
            let size = syncsafe(b, 6)
            guard (2...4).contains(major), 10 + size <= b.count else { throw Failure.damaged("the MP3's tag is damaged") }
            audio = 10 + size + (major == 4 && flags & 0x10 != 0 ? 10 : 0)
            var body = Array(b[10..<(10 + size)])
            if flags & 0x80 != 0, major < 4 { body = deunsync(body) }    // whole-tag unsynchronisation (2.4 does it per frame)
            var p = 0
            if flags & 0x40 != 0 {                                         // extended header: dropped
                if major == 3 { p = 4 + be32(body, 0) } else if major == 4 { p = syncsafe(body, 0) }
            }
            frames = major == 2 ? frames22(body, p) : frames34(body, p, v4: major == 4)
            version = major == 2 ? 3 : major
        }
        // Some files have padding or junk between the tag and the first audio frame: leave it.

        func text(_ id: String) -> String? {
            guard let f = frames.first(where: { $0.id == id }) else { return nil }
            return decodeText(f.body)
        }
        func set(_ id: String, _ value: String?) {
            let at = frames.firstIndex { $0.id == id }
            frames.removeAll { $0.id == id }
            guard let value, !value.isEmpty else { return }
            let f = Frame(id: id, flags: [0, 0], body: encodeText(value, v4: version == 4))
            frames.insert(f, at: min(at ?? frames.count, frames.count))
        }
        /// "3/12": keep the total when only the number changes.
        func numberWithTotal(_ id: String, _ v: String) -> String {
            guard !v.isEmpty, let old = text(id), let slash = old.firstIndex(of: "/") else { return v }
            return v + old[slash...]
        }
        for (field, v) in ch {
            switch field {
            case .title: set("TIT2", v)
            case .artist: set("TPE1", v)
            case .albumArtist: set("TPE2", v)
            case .album: set("TALB", v)
            case .genre: set("TCON", v)
            case .track: set("TRCK", numberWithTotal("TRCK", v))
            case .disc: set("TPOS", numberWithTotal("TPOS", v))
            case .year:
                set("TYER", nil); set("TDRC", nil); set("TDAT", nil); set("TIME", nil)
                set(version == 4 ? "TDRC" : "TYER", v)
            }
        }

        var out = [UInt8]()
        for f in frames {
            out += Array(f.id.utf8)
            out += version == 4 ? toSyncsafe(f.body.count) : toBE32(f.body.count)
            out += f.flags
            out += f.body
        }
        let padding = 2048
        var tag: [UInt8] = [0x49, 0x44, 0x33, version, 0, 0] + toSyncsafe(out.count + padding)
        tag += out
        tag += [UInt8](repeating: 0, count: padding)

        var rest = Array(b[audio...])
        updateID3v1(&rest, ch)
        return Data(tag + rest)
    }

    private static func frames34(_ b: [UInt8], _ start: Int, v4: Bool) -> [Frame] {
        var out: [Frame] = [], p = start
        func validID(_ at: Int) -> Bool {
            guard at + 4 <= b.count else { return at >= b.count }
            return b[at] == 0 || b[at..<(at + 4)].allSatisfy { (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) }
        }
        while p + 10 <= b.count, b[p] != 0 {
            let id = String(decoding: b[p..<(p + 4)], as: UTF8.self)
            var size = v4 ? syncsafe(b, p + 4) : be32(b, p + 4)
            // Old iTunes wrote 2.4 sizes as plain numbers: use whichever lands on the next frame.
            if v4, !validID(p + 10 + size), validID(p + 10 + be32(b, p + 4)) { size = be32(b, p + 4) }
            let end = p + 10 + size
            guard end <= b.count else { break }
            out.append(Frame(id: id, flags: [b[p + 8], b[p + 9]], body: Array(b[(p + 10)..<end])))
            p = end
        }
        return out
    }

    /// ID3v2.2 (3-letter frames): the common ones, renamed for 2.3.
    private static func frames22(_ b: [UInt8], _ start: Int) -> [Frame] {
        let map = ["TT2": "TIT2", "TP1": "TPE1", "TP2": "TPE2", "TAL": "TALB", "TRK": "TRCK", "TPA": "TPOS",
                   "TYE": "TYER", "TCO": "TCON", "TCM": "TCOM", "TT1": "TIT1", "TT3": "TIT3", "TBP": "TBPM",
                   "TEN": "TENC", "TPB": "TPUB", "TCP": "TCMP", "COM": "COMM", "ULT": "USLT", "TXX": "TXXX"]
        var out: [Frame] = [], p = start
        while p + 6 <= b.count, b[p] != 0 {
            let id = String(decoding: b[p..<(p + 3)], as: UTF8.self)
            let size = Int(b[p + 3]) << 16 | Int(b[p + 4]) << 8 | Int(b[p + 5])
            let end = p + 6 + size
            guard end <= b.count else { break }
            var body = Array(b[(p + 6)..<end])
            if id == "PIC", body.count > 5 {      // PIC: 3-letter image format → APIC: MIME type
                let fmt = String(decoding: body[1..<4], as: UTF8.self).uppercased()
                let mime = Array((fmt == "PNG" ? "image/png" : "image/jpeg").utf8)
                body = [body[0]] + mime + [0] + Array(body[4...])
                out.append(Frame(id: "APIC", flags: [0, 0], body: body))
            } else if let n = map[id] {
                out.append(Frame(id: n, flags: [0, 0], body: body))
            }
            p = end
        }
        return out
    }

    private static func updateID3v1(_ b: inout [UInt8], _ ch: Changes) {
        let n = b.count
        guard n >= 128, b[n - 128] == 0x54, b[n - 127] == 0x41, b[n - 126] == 0x47 else { return }   // "TAG"
        func put(_ s: String, _ at: Int, _ len: Int) {
            let bytes = Array((s.data(using: .isoLatin1, allowLossyConversion: true) ?? Data()).prefix(len))
            for i in 0..<len { b[n - 128 + at + i] = i < bytes.count ? bytes[i] : 0 }
        }
        if let v = ch[.title] { put(v, 3, 30) }
        if let v = ch[.artist] { put(v, 33, 30) }
        if let v = ch[.album] { put(v, 63, 30) }
        if let v = ch[.year] { put(v, 93, 4) }
        if let v = ch[.track], b[n - 128 + 125] == 0 { b[n - 128 + 126] = UInt8(min(255, Int(v) ?? 0)) }   // ID3v1.1
    }

    private static func decodeText(_ body: [UInt8]) -> String? {
        guard let enc = body.first else { return nil }
        let raw = Data(body.dropFirst())
        let s: String?
        switch enc {
        case 0: s = String(data: raw, encoding: .isoLatin1)
        case 1: s = String(data: raw, encoding: .utf16)
        case 2: s = String(data: raw, encoding: .utf16BigEndian)
        default: s = String(data: raw, encoding: .utf8)
        }
        return s?.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    /// 2.4: UTF-8. 2.3: Latin-1 when it fits, else UTF-16 (2.3 has no UTF-8).
    private static func encodeText(_ s: String, v4: Bool) -> [UInt8] {
        if v4 { return [3] + Array(s.utf8) }
        if let l = s.data(using: .isoLatin1) { return [0] + [UInt8](l) }
        return [1, 0xFF, 0xFE] + s.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    private static func deunsync(_ b: [UInt8]) -> [UInt8] {
        var out = [UInt8](); out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            out.append(b[i])
            if b[i] == 0xFF, i + 1 < b.count, b[i + 1] == 0 { i += 1 }
            i += 1
        }
        return out
    }

    private static func syncsafe(_ b: [UInt8], _ i: Int) -> Int {
        guard i + 4 <= b.count else { return 0 }
        return Int(b[i] & 0x7F) << 21 | Int(b[i + 1] & 0x7F) << 14 | Int(b[i + 2] & 0x7F) << 7 | Int(b[i + 3] & 0x7F)
    }
    private static func be32(_ b: [UInt8], _ i: Int) -> Int {
        guard i + 4 <= b.count else { return 0 }
        return Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
    }
    private static func toSyncsafe(_ n: Int) -> [UInt8] { [UInt8(n >> 21 & 0x7F), UInt8(n >> 14 & 0x7F), UInt8(n >> 7 & 0x7F), UInt8(n & 0x7F)] }
    private static func toBE32(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)] }

    // MARK: FLAC

    private static func flac(_ data: Data, _ ch: Changes) throws -> Data {
        let b = [UInt8](data)
        var start = 0
        if b.count > 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 { start = 10 + syncsafe(b, 6) }   // an ID3 tag before it: kept
        guard b.count > start + 8, Array(b[start..<(start + 4)]) == Array("fLaC".utf8) else {
            throw Failure.damaged("not a FLAC file")
        }
        var blocks: [(type: UInt8, body: [UInt8])] = []
        var p = start + 4, last = false
        while !last {
            guard p + 4 <= b.count else { throw Failure.damaged("the FLAC file is damaged") }
            last = b[p] & 0x80 != 0
            let type = b[p] & 0x7F
            let len = Int(b[p + 1]) << 16 | Int(b[p + 2]) << 8 | Int(b[p + 3])
            guard p + 4 + len <= b.count else { throw Failure.damaged("the FLAC file is damaged") }
            blocks.append((type, Array(b[(p + 4)..<(p + 4 + len)])))
            p += 4 + len
        }
        guard blocks.first?.type == 0 else { throw Failure.damaged("the FLAC file is damaged") }

        // Vorbis comment: vendor string, then "KEY=value" lines (little-endian lengths).
        var vendor = Array("The Unforgettable Sound".utf8)
        var comments: [String] = []
        if let vc = blocks.first(where: { $0.type == 4 })?.body {
            var q = 0
            func le32() -> Int? {
                guard q + 4 <= vc.count else { return nil }
                defer { q += 4 }
                return Int(vc[q]) | Int(vc[q + 1]) << 8 | Int(vc[q + 2]) << 16 | Int(vc[q + 3]) << 24
            }
            if let n = le32(), q + n <= vc.count { vendor = Array(vc[q..<(q + n)]); q += n }
            for _ in 0..<(le32() ?? 0) {
                guard let n = le32(), q + n <= vc.count else { break }
                comments.append(String(decoding: vc[q..<(q + n)], as: UTF8.self))
                q += n
            }
        }
        let keys: [Field: [String]] = [
            .title: ["TITLE"], .artist: ["ARTIST"], .albumArtist: ["ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST"],
            .album: ["ALBUM"], .track: ["TRACKNUMBER"], .disc: ["DISCNUMBER"], .year: ["DATE", "YEAR"], .genre: ["GENRE"],
        ]
        for (field, v) in ch {
            let names = keys[field]!
            comments.removeAll { c in names.contains(c.split(separator: "=", maxSplits: 1).first.map { $0.uppercased() } ?? "") }
            if !v.isEmpty { comments.append(names[0] + "=" + v) }
        }
        func le(_ n: Int) -> [UInt8] { [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24 & 0xFF)] }
        var vc = le(vendor.count) + vendor + le(comments.count)
        for c in comments { let u = Array(c.utf8); vc += le(u.count) + u }
        guard vc.count < 1 << 24 else { throw Failure.damaged("the tags are too large") }

        // STREAMINFO, the comment, the other blocks (seek table, pictures, …), then padding.
        let kept = [blocks[0], (UInt8(4), vc)] + blocks.dropFirst().filter { $0.type != 4 && $0.type != 1 } + [(UInt8(1), [UInt8](repeating: 0, count: 4096))]
        var out = Array(b[..<start]) + Array("fLaC".utf8)
        for (i, blk) in kept.enumerated() {
            let n = blk.body.count
            out += [blk.type | (i == kept.count - 1 ? 0x80 : 0), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
            out += blk.body
        }
        return Data(out + b[p...])
    }

    // MARK: MP4

    private static func mp4(_ url: URL, _ ch: Changes) async throws {
        let asset = AVURLAsset(url: url)
        var items = try await asset.load(.metadata)
        let ids: [Field: [AVMetadataIdentifier]] = [
            .title: [.iTunesMetadataSongName, .commonIdentifierTitle, .quickTimeMetadataTitle],
            .artist: [.iTunesMetadataArtist, .commonIdentifierArtist, .quickTimeMetadataArtist],
            .albumArtist: [.iTunesMetadataAlbumArtist],
            .album: [.iTunesMetadataAlbum, .commonIdentifierAlbumName, .quickTimeMetadataAlbum],
            .track: [.iTunesMetadataTrackNumber], .disc: [.iTunesMetadataDiscNumber],
            .year: [.iTunesMetadataReleaseDate, .commonIdentifierCreationDate],
            .genre: [.iTunesMetadataUserGenre, .iTunesMetadataPredefinedGenre, .quickTimeMetadataGenre],
        ]
        // the totals in "track 3 of 12", kept when only the number changes
        var totals: [Field: Int] = [:]
        for item in items {
            guard let id = item.identifier, id == .iTunesMetadataTrackNumber || id == .iTunesMetadataDiscNumber,
                  let d = try? await item.load(.dataValue), d.count >= 6 else { continue }
            let t = Int(d[d.startIndex + 4]) << 8 | Int(d[d.startIndex + 5])
            if t > 0 { totals[id == .iTunesMetadataTrackNumber ? .track : .disc] = t }
        }
        let drop = Set(ch.keys.flatMap { ids[$0]! })
        items.removeAll { $0.identifier.map(drop.contains) ?? false }
        for (field, v) in ch where !v.isEmpty {
            let m = AVMutableMetadataItem()
            m.identifier = ids[field]![0]
            switch field {
            case .track, .disc:
                let n = min(65535, Int(v) ?? 0), t = totals[field] ?? 0
                var bytes: [UInt8] = [0, 0, UInt8(n >> 8), UInt8(n & 0xFF), UInt8(t >> 8), UInt8(t & 0xFF)]
                if field == .track { bytes += [0, 0] }
                m.value = Data(bytes) as NSData
                m.dataType = kCMMetadataBaseDataType_RawData as String
            default:
                m.value = v as NSString
                m.dataType = kCMMetadataBaseDataType_UTF8 as String
            }
            items.append(m)
        }
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.damaged("can't open the M4A file")
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.deletingPathExtension().lastPathComponent).uts-tags.m4a")
        try? FileManager.default.removeItem(at: tmp)
        ex.outputURL = tmp
        ex.outputFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .m4a
        ex.metadata = items
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in ex.exportAsynchronously { c.resume() } }
        guard ex.status == .completed else {
            try? FileManager.default.removeItem(at: tmp)
            throw ex.error ?? Failure.damaged("couldn't write the M4A file")
        }
        do { _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp) }
        catch { try? FileManager.default.removeItem(at: tmp); throw error }
    }
}
