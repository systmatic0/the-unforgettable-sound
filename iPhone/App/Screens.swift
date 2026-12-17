import SwiftUI

// The pages, laid out like the Mac app's (web/app.js): a big bold title, zebra-striped rows,
// album covers in a grid, an album's cover beside its name with Play and Shuffle.

/// A page: the Mac's background, a big title at the top of what scrolls.
struct Page<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let title { Text(title).pageTitle().padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 10) }
                content
            }
            .padding(.bottom, 24)
        }
        .background(Theme.bg)
        .scrollContentBackground(.hidden)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct AlbumsScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var search = ""
    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? library.albums
            : library.albums.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q) }
        Page(title: "Albums") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                ForEach(shown) { a in
                    let now = player.current?.albumID == a.id
                    NavigationLink(value: a) {
                        VStack(alignment: .leading, spacing: 3) {
                            GeometryReader { g in Cover(albumID: a.id, size: g.size.width, corner: 4) }
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(alignment: .bottomTrailing) { if now { NowBadge(moving: player.isPlaying) } }
                                .padding(.bottom, 4)
                            Text(a.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                .foregroundStyle(now ? Theme.accent : Theme.text)
                            Text([a.artist, a.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

struct AlbumScreen: View {
    @Environment(Player.self) private var player
    var album: Album
    var body: some View {
        Page(title: nil) {
            HStack(alignment: .top, spacing: 14) {
                Cover(albumID: album.id, size: 132, corner: 4).shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 4) {
                    Spacer(minLength: 0)
                    Text(album.title).font(.system(size: 24, weight: .heavy)).tracking(-0.3).foregroundStyle(Theme.text).lineLimit(3)
                    HStack(spacing: 0) {
                        if album.artist == "Various Artists" {
                            Text(album.artist).fontWeight(.semibold).foregroundStyle(Theme.text)
                        } else {
                            NavigationLink(value: ArtistRef(name: album.artist)) {          // up to the artist's albums
                                Text(album.artist).fontWeight(.semibold).foregroundStyle(Theme.text)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Shows the artist's albums")
                        }
                        Text(verbatim: album.year.map { " · " + String($0) } ?? "").foregroundStyle(Theme.dim)
                    }
                    .font(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 0)
                    PlayButtons(tracks: album.tracks)
                }
                .frame(height: 132)
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
            SongHeader()
            ForEach(Array(album.tracks.enumerated()), id: \.element.id) { i, t in
                SongRow(track: t, index: i, showArtist: t.artist != album.artist && album.artist == "Various Artists")
                    .onTapGesture { player.play(album.tracks, from: i) }
            }
            Footer(tracks: album.tracks)
        }
    }
}

/// Under a list: "15 songs, 50:48 total time" (the Mac's status line).
struct Footer: View {
    var tracks: [Track]
    var body: some View {
        Text("\(tracks.count) song\(tracks.count == 1 ? "" : "s"), \(time(tracks.reduce(0) { $0 + $1.duration })) total time")
            .font(.system(size: 12)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity).padding(.top, 12)
    }
}

/// Play and Shuffle, at the top of an album or playlist.
struct PlayButtons: View {
    @Environment(Player.self) private var player
    var tracks: [Track]
    var body: some View {
        HStack(spacing: 8) {
            PillButton(title: "Play") { if player.shuffle { player.toggleShuffle() }; player.play(tracks) }
            PillButton(title: "Shuffle") { if !player.shuffle { player.shuffle = true }; player.play(tracks, from: Int.random(in: tracks.indices)) }
        }
    }
}

func songsText(_ t: [Track]) -> String {
    let mins = Int(t.reduce(0) { $0 + $1.duration } / 60)
    return "\(t.count) song\(t.count == 1 ? "" : "s"), \(mins) min"
}

struct ArtistRef: Hashable { var name: String }

/// A plain row in a list (artists, playlists): zebra striped, a picture, a name, a note.
struct ListRow<Pic: View>: View {
    var index: Int
    var title: String
    var sub: String
    @ViewBuilder var pic: Pic
    var body: some View {
        HStack(spacing: 12) {
            pic
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 15)).foregroundStyle(Theme.text).lineLimit(1)
                Text(sub).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim.opacity(0.6))
        }
        .padding(.horizontal, 16).frame(height: 56)
        .background(index % 2 == 1 ? Theme.zebra : .clear)
        .contentShape(Rectangle())
    }
}

struct ArtistsScreen: View {
    @Environment(Library.self) private var library
    @State private var search = ""
    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? library.artists : library.artists.filter { $0.name.localizedCaseInsensitiveContains(q) }
        Page(title: "Artists") {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, a in
                NavigationLink(value: ArtistRef(name: a.name)) {
                    ListRow(index: i, title: a.name, sub: "\(a.albums.count) album\(a.albums.count == 1 ? "" : "s") · \(a.songCount) songs") {
                        Cover(albumID: a.albums[0].id, size: 40, corner: 20)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct ArtistScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    var name: String
    var body: some View {
        let albums = library.artists.first { $0.name == name }?.albums ?? []
        let all = albums.flatMap(\.tracks)
        Page(title: name) {
            PlayButtons(tracks: all).padding(.horizontal, 16).padding(.bottom, 6)
            ForEach(Array(albums.enumerated()), id: \.element.id) { i, a in
                NavigationLink(value: a) {
                    ListRow(index: i, title: a.title, sub: ([a.year.map(String.init)] + [songsText(a.tracks)]).compactMap { $0 }.joined(separator: " · ")) {
                        Cover(albumID: a.id, size: 44, corner: 3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct PlaylistsScreen: View {
    @Environment(Library.self) private var library
    var body: some View {
        Page(title: "Playlists") {
            ForEach(Array(library.playlists.enumerated()), id: \.element.id) { i, p in
                NavigationLink(value: p) {
                    ListRow(index: i, title: p.name, sub: songsText(library.playlistTracks(p))) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 3).fill(Theme.active)
                            Image(systemName: p.id == "liked" ? "heart.fill" : "music.note.list").foregroundStyle(Theme.accent)
                        }
                        .frame(width: 40, height: 40)
                    }
                }
                .buttonStyle(.plain)
            }
            if library.playlists.isEmpty {
                Text("No playlists on this iPhone. Add one to it on the Mac (Devices).").font(.system(size: 14)).foregroundStyle(Theme.dim).padding(16)
            }
        }
    }
}

struct PlaylistScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    var playlist: Playlist
    var body: some View {
        let tracks = library.playlistTracks(playlist)
        Page(title: playlist.name) {
            PlayButtons(tracks: tracks).padding(.horizontal, 16).padding(.bottom, 12)
            SongHeader()
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                SongRow(track: t, index: i, showCover: true)
                    .onTapGesture { player.play(tracks, from: i) }
            }
            Footer(tracks: tracks)
        }
    }
}

struct SongsScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var search = ""
    @AppStorage("songsSort2") private var sort = "artist"     // (a new key: artist is the new default)
    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        var list = q.isEmpty ? library.songs : library.songs.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q) || $0.album.localizedCaseInsensitiveContains(q)
        }
        switch sort {
        case "plays": list.sort { library.playCount($0.id) > library.playCount($1.id) }
        case "recent": list.sort { (library.lastPlayed[$0.id] ?? .distantPast) > (library.lastPlayed[$1.id] ?? .distantPast) }
        case "added": list.sort { $0.addedAt > $1.addedAt }
        case "artist":          // the artist, then each album's songs in order
            list.sort {
                let a = $0.artist.localizedStandardCompare($1.artist)
                if a != .orderedSame { return a == .orderedAscending }
                let b = $0.album.localizedStandardCompare($1.album)
                if b != .orderedSame { return b == .orderedAscending }
                return ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0)
            }
        default: break
        }
        let shown = list
        return Page(title: "All Songs") {
            SongHeader()
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, t in
                SongRow(track: t, index: i)
                    .onTapGesture { player.play(shown, from: i) }
            }
            Footer(tracks: shown)
        }
        .toolbar {
            Menu {
                Picker("Sort", selection: $sort) {
                    Text("Artist").tag("artist")
                    Text("Title").tag("title")
                    Text("Most Played").tag("plays")
                    Text("Recently Played").tag("recent")
                    Text("Recently Added").tag("added")
                }
            } label: { Image(systemName: "arrow.up.arrow.down") }
        }
    }
}
