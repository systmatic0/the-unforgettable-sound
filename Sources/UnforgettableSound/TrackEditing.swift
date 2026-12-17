import Foundation

/// Edit Info (the song menu): new title, artist, … for songs, written into the
/// audio files themselves (TagWriter) and into the library; one song's file can
/// also be renamed. The song's copy in iCloud Drive's Music folder gets the
/// same change, so both stay alike.
extension AppDelegate {
    /// `fields` uses the page's keys (ti, ar, aa, al, n, dn, y, g); "" clears one.
    /// `name` is the new file name without its extension (one song only).
    /// Calls `done` with what to tell the user.
    func editTracks(_ ids: [String], fields: [String: String], name: String?, done: @escaping (String) -> Void) {
        let keyOf: [String: TagWriter.Field] = ["ti": .title, "ar": .artist, "aa": .albumArtist, "al": .album,
                                                "n": .track, "dn": .disc, "y": .year, "g": .genre]
        var changes = TagWriter.Changes()
        for (k, v) in fields {
            guard let f = keyOf[k] else { continue }
            var v = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if [.track, .disc, .year].contains(f) { v = Int(v.filter(\.isNumber).prefix(5)).map { $0 > 0 ? String($0) : "" } ?? "" }
            if [.title, .artist, .album].contains(f), v.isEmpty { continue }     // every song has these
            changes[f] = v
        }
        let olds = ids.compactMap { store.tracks[$0] }
        var newName = ids.count == 1 ? name?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        if let n = newName {
            newName = n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if n.isEmpty || n.hasPrefix(".") { done("That file name won't work"); return }
            if newName == olds.first?.originalURL.deletingPathExtension().lastPathComponent { newName = nil }
        }
        guard !olds.isEmpty, !changes.isEmpty || newName != nil else { done(""); return }

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var updated: [Track] = [], problems: [String] = [], notHere = 0
            for var t in olds {
                // The album artist follows the artist when they were the same name (any letter case),
                // else the album page would still show the old one.
                var changes = changes
                if let a = changes[.artist], changes[.albumArtist] == nil, let aa = t.albumArtist,
                   Track.norm(aa) == Track.norm(t.artist) { changes[.albumArtist] = a }
                let original = t.originalURL
                var files: [URL] = []
                if fm.fileExists(atPath: original.path) { files.append(original) }
                // its iCloud copy: only one in the same folder name, so a song never edits another that shares its file name
                if let c = ICloudMusic.find(t.path), c.standardizedFileURL.path != original.standardizedFileURL.path,
                   c.pathComponents.suffix(2).map { $0.lowercased() } == original.pathComponents.suffix(2).map { $0.lowercased() } {
                    if ICloudMusic.needsDownload(c) { if files.isEmpty { notHere += 1 } } else { files.append(c) }
                } else if files.isEmpty { notHere += 1 }

                if let n = newName {
                    guard fm.fileExists(atPath: original.path) else {
                        problems.append("can't rename it: the file isn't on this Mac"); continue
                    }
                    let ext = original.pathExtension
                    var renamed: [URL] = []
                    var failed: String?
                    for f in files {
                        let to = f.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? n : n + "." + ext)
                        let sameFile = to.path.lowercased() == f.path.lowercased()          // only the letter case changes
                        if !sameFile, fm.fileExists(atPath: to.path) { failed = "a file called \(to.lastPathComponent) is already there"; break }
                        if rename(f.path, to.path) != 0 { failed = String(cString: strerror(errno)); break }
                        renamed.append(to)
                    }
                    if let failed {
                        for (i, to) in renamed.enumerated() { _ = rename(to.path, files[i].path) }    // put back the ones done
                        problems.append("can't rename it: \(failed)"); continue
                    }
                    files = renamed
                    t.path = Track.storedPath(renamed[0])
                }

                for f in files where !changes.isEmpty {
                    guard TagWriter.canWrite(f) else {
                        problems.append("\(f.pathExtension.uppercased()) files can't hold these tags, so the change is in the app only"); break
                    }
                    do { try await TagWriter.write(f, changes) }
                    catch { problems.append("\(f.lastPathComponent): \(error.localizedDescription)"); NSLog("Edit Info: \(f.path): \(error)") }
                }
                for (f, v) in changes {
                    switch f {
                    case .title: t.title = v
                    case .artist: t.artist = v
                    case .album: t.album = v
                    case .albumArtist: t.albumArtist = v.isEmpty ? nil : v
                    case .genre: t.genre = v.isEmpty ? nil : v
                    case .track: t.trackNumber = Int(v)
                    case .disc: t.discNumber = Int(v)
                    case .year: t.year = Int(v)
                    }
                }
                if let size = (try? t.originalURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { t.fileSize = Int64(size) }
                updated.append(t)
            }
            ICloudMusic.rescan()
            let saved = updated, issues = problems, away = notHere
            await MainActor.run {
                for t in saved {
                    self.store.replaceTrack(t)
                    Artwork.forget(t.albumID)
                }
                if !saved.isEmpty { self.store.saveTracks() }
                self.local.libraryChanged()
                self.local.pushState()
                self.updateNowPlaying()
                var msg = saved.count == 1 ? "Saved" : "Saved \(saved.count) songs"
                if saved.isEmpty { msg = "Nothing changed" }
                if away > 0 { msg += ". \(away == 1 ? "Its file isn't" : "\(away) files aren't") on this Mac, so \(away == 1 ? "it's" : "they're") changed in the app only" }
                if let first = issues.first { msg += (saved.isEmpty ? ": " : ", but ") + first + (issues.count > 1 ? " (and \(issues.count - 1) more)" : "") }
                done(msg)
            }
        }
    }
}
