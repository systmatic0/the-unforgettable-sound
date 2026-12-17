import CryptoKit
import Foundation
import Observation

/// Scrobbles this iPhone's listens to Last.fm itself, with the Mac's account: the Mac's cable
/// sync brings its Last.fm login (Library/Application Support/lastfm.json, out of sight in
/// Files). The Macs leave the iPhone's listens alone (Scrobbler.swift on the Mac skips "iphone"
/// ones), so each listen is sent once.
///
/// The queue is "iPhone plays.jsonl": every line after the first `sent` that is less than
/// 14 days old (Last.fm's limit), 50 per request, as the Mac does.
@Observable final class Scrobbler {
    private struct Creds: Codable { var apiKey: String; var secret: String; var session: String?; var user: String? }
    private let api = URL(string: "https://ws.audioscrobbler.com/2.0/")!
    private static let credsURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("lastfm.json")

    private(set) var user: String?
    private(set) var waiting = 0              // listens not sent yet
    private(set) var problem: String?
    private(set) var lastSent: Date?
    private var busy = false

    /// Lines of "iPhone plays.jsonl" sent (or skipped). The first time: from the listens the Mac
    /// had already taken in (and sent) before the iPhone scrobbled itself.
    private var sent: Int? {
        get { UserDefaults.standard.object(forKey: "lastfmSent") as? Int }
        set { UserDefaults.standard.set(newValue, forKey: "lastfmSent") }
    }

    private var creds: Creds? {
        (try? Data(contentsOf: Self.credsURL)).flatMap { try? JSONDecoder().decode(Creds.self, from: $0) }
    }

    init() { user = creds?.user }

    @MainActor private func set(user u: String?, waiting w: Int, problem p: String?, sent s: Bool) {
        user = u; waiting = w; problem = p
        if s { lastSent = Date() }
    }

    func flush(_ events: [PlayEvent], tracks: [String: Track], already: Int = 0) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let c = creds
        if sent == nil { sent = already }
        let from = min(sent ?? 0, events.count)
        let oldest = Date().addingTimeInterval(-14 * 86400 + 3600)
        let pending = events.enumerated().dropFirst(from).filter { $0.element.at > oldest && tracks[$0.element.t] != nil }
        guard let c, let sk = c.session else {
            await set(user: nil, waiting: pending.count, problem: nil, sent: false)
            return
        }
        if pending.isEmpty { sent = events.count; await set(user: c.user, waiting: 0, problem: nil, sent: false); return }
        var didSend = false, problem: String?
        for start in stride(from: 0, to: pending.count, by: 50) {
            let chunk = Array(pending[start..<min(start + 50, pending.count)])
            var p = ["sk": sk]
            for (i, (_, e)) in chunk.enumerated() {
                let t = tracks[e.t]!
                p["artist[\(i)]"] = t.artist
                p["track[\(i)]"] = t.title
                if !t.album.isEmpty { p["album[\(i)]"] = t.album }
                p["timestamp[\(i)]"] = String(Int(e.at.timeIntervalSince1970))
                if t.duration > 0 { p["duration[\(i)]"] = String(Int(t.duration)) }
                if let aa = t.albumArtist, aa != t.artist { p["albumArtist[\(i)]"] = aa }
            }
            do {
                _ = try await call("track.scrobble", p, c)
                sent = chunk.last!.offset + 1
                didSend = true
            } catch LastfmError.api(let code, let msg) where ![11, 16, 29].contains(code) {
                if code == 9 { problem = "Last.fm turned this login down. Connect again on the Mac, then sync."; break }
                problem = "Last.fm rejected some listens: \(msg)"
                sent = chunk.last!.offset + 1                // don't get stuck on a bad one
            } catch {
                problem = nil                                // offline or Last.fm busy: later
                break
            }
        }
        let left = events.enumerated().dropFirst(sent ?? 0).filter { $0.element.at > oldest && tracks[$0.element.t] != nil }.count
        await set(user: c.user, waiting: left, problem: problem, sent: didSend)
    }

    /// "Now playing" on your Last.fm profile.
    func nowPlaying(_ t: Track) {
        guard let c = creds, let sk = c.session else { return }
        var p = ["artist": t.artist, "track": t.title, "album": t.album, "sk": sk]
        if t.duration > 0 { p["duration"] = String(Int(t.duration)) }
        if let aa = t.albumArtist, aa != t.artist { p["albumArtist"] = aa }
        Task { _ = try? await call("track.updateNowPlaying", p, c) }
    }

    enum LastfmError: Error { case api(Int, String) }

    private func call(_ method: String, _ params: [String: String], _ c: Creds) async throws -> [String: Any] {
        var p = params
        p["method"] = method
        p["api_key"] = c.apiKey
        let base = p.keys.sorted().map { $0 + p[$0]! }.joined() + c.secret
        p["api_sig"] = Insecure.MD5.hash(data: Data(base.utf8)).map { String(format: "%02x", $0) }.joined()
        p["format"] = "json"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = p.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(v.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        var req = URLRequest(url: api)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("TheUnforgettableSound/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(body.utf8)
        req.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: req)
        let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let code = o["error"] as? Int { throw LastfmError.api(code, o["message"] as? String ?? "") }
        return o
    }
}
