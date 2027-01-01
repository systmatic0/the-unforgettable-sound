import SwiftUI

@main
struct UnforgettableSoundApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate      // (which way up: CarScreen.swift)
    @State private var library: Library
    @State private var player: Player
    @Environment(\.scenePhase) private var phase

    init() {
        let l = Library()
        _library = State(initialValue: l)
        _player = State(initialValue: Player(library: l))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Theme.accent)
                .environment(library)
                .environment(player)
        }
        .onChange(of: phase) { _, p in
            if p == .active { library.reloadIfSynced(); library.share(); player.lookForMac(); player.remote.reconnect() }
        }
    }
}

/// Like the Mac app: the player bar on top (its round play button, the song, the progress),
/// the library below: one stack, a switch at its top for Songs, Albums, Artists and Playlists
/// (the Mac's sidebar), each going in and out of the same pages.
struct RootView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var showPlayer = false
    @State private var showVis = false
    @State private var showCar = false
    @State private var showSettings = false
    @State private var splash = true
    @State private var section = "songs"            // opens on All Songs every time (Playlists: hidden for now)
    @AppStorage("catalog") private var catalog = "albums"
    @State private var path = NavigationPath()

    var body: some View {
        VStack(spacing: 0) {
            if library.isEmpty {
                ContentUnavailableView {
                    Label("No Songs Yet", systemImage: "cable.connector")
                } description: {
                    Text("Connect this iPhone to your Mac with a cable. In The Unforgettable Sound on the Mac, add it on the Devices page, choose albums for it, and Sync.")
                }
                .frame(maxHeight: .infinity)
                .background(Theme.bg)
            } else {
                stack(path: $path) {
                    VStack(spacing: 0) {
                        Picker("Show", selection: $section) {
                            Text("All Songs").tag("songs")
                            Text("Catalog").tag("catalog")
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(Theme.bg)
                        if section == "catalog" {
                            // The catalog: all albums, or all artists (remembered).
                            Picker("Catalog", selection: $catalog) {
                                Text("Albums").tag("albums")
                                Text("Artists").tag("artists")
                            }
                            .pickerStyle(.segmented)
                            .padding(.horizontal, 16).padding(.bottom, 8)
                            .background(Theme.bg)
                            if catalog == "artists" { ArtistsScreen() } else { AlbumsScreen() }
                        } else {
                            SongsScreen()
                        }
                    }
                }
            }
            PlayerBar(open: { showPlayer = true }, vis: { showVis = true })      // at the foot (Now Playing above it)
        }
        .background(Theme.bar.ignoresSafeArea())
        .overlay { if splash { Splash().transition(.opacity) } }
        .task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(.easeOut(duration: 0.5)) { splash = false }
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in library.share() }
        .sheet(isPresented: $showSettings) { SettingsScreen() }
        .sheet(isPresented: $showPlayer) { NowPlayingScreen(vis: { showPlayer = false; showVis = true }, car: { showPlayer = false; showCar = true }) }
        .fullScreenCover(isPresented: $showVis) { VisualizerScreen() }
        .fullScreenCover(isPresented: $showCar) { CarScreen() }
        #if DEBUG
        .task {
            // Simulator tests: UTS_DEMO="<album>|<song number>|player|vis|car|drive|close|setup|pick|menu|near|flip" opens it and plays.
            guard let d = ProcessInfo.processInfo.environment["UTS_DEMO"]?.split(separator: "|").map(String.init),
                  let a = library.albums.first(where: { $0.title == d[0] }) else { return }
            section = "catalog"; catalog = "albums"
            path.append(a)
            if d.count > 1, let n = Int(d[1]) { player.play(a.tracks, from: n - 1) }
            try? await Task.sleep(for: .seconds(1))
            if d.contains("player") { showPlayer = true }
            if d.contains("vis") { showVis = true }
            if d.contains("car") { showCar = true }
            if d.contains("drive") { try? await Task.sleep(for: .seconds(3)); CarShortcuts.shared.drive(to: CarShortcuts.shared.home) }
            if d.contains("near") { try? await Task.sleep(for: .seconds(3)); CarShortcuts.shared.find("gas station") }
            if d.contains("close") { try? await Task.sleep(for: .seconds(3)); showCar = false }
        }
        #endif
    }

    private func stack<V: View>(path: Binding<NavigationPath>, @ViewBuilder _ root: () -> V) -> some View {
        NavigationStack(path: path) {
            root()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showCar = true } label: { Image(systemName: "car.fill") }.accessibilityLabel("Car mode")
                    }
                }
                .navigationDestination(for: Album.self) { AlbumScreen(album: $0) }
                .navigationDestination(for: ArtistRef.self) { ArtistScreen(name: $0.name) }
                .navigationDestination(for: Playlist.self) { PlaylistScreen(playlist: $0) }
        }
    }
}

/// The round play button (the Mac's #play): a light disc, the icon dark.
struct RoundPlay: View {
    @Environment(Player.self) private var player
    var size: CGFloat
    var body: some View {
        Button { player.toggle() } label: {
            ZStack {
                Circle().fill(Theme.playButton).shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: size * 0.38, weight: .bold))
                    .foregroundStyle(Theme.onPlayButton)
                    .offset(x: player.isPlaying ? 0 : size * 0.03)
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(.plain)
    }
}

/// The Mac's player bar: ⏮ ⏯ ⏭, the song and where it is; the alien opens the visualizer.
struct PlayerBar: View {
    @Environment(Player.self) private var player
    var open: () -> Void
    var vis: () -> Void
    var body: some View {
        let t = player.current
        HStack(spacing: 10) {
            RoundPlay(size: 40)
            // The song: title, artist and progress, all on the left (a tap: Now Playing).
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t?.title ?? "Not Playing").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(t.map { "\($0.artist) – \($0.album)" } ?? " ").font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
                    Progress(height: 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture { if t != nil { open() } }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens Now Playing")
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Theme.bar)
        .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.25)).frame(height: 0.5) }
    }
}

/// Where the music plays: this iPhone, or the Mac on the same Wi-Fi (its remote control).
struct PlayingOn: View {
    @Environment(Player.self) private var player
    var body: some View {
        let r = player.remote
        Menu {
            Button { player.playOnMac(false) } label: {
                Label("This iPhone", systemImage: player.onMac ? "iphone" : "checkmark")
            }
            if !r.hasKey {
                Text("Sync with the Mac once to use it as a remote")
            } else if r.found.isEmpty {
                Text("Looking for your Mac…")
            } else {
                ForEach(r.found, id: \.self) { name in
                    Button { player.playOnMac(true) } label: {
                        Label(name, systemImage: player.onMac ? "checkmark" : "desktopcomputer")
                    }
                }
            }
        } label: {
            // A pill like the Visualizer's beside it: where it plays, by name.
            HStack(spacing: 8) {
                Image(systemName: player.onMac ? "desktopcomputer" : "iphone")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(player.onMac ? Theme.accent : Theme.text)
                Text(player.onMac ? (r.mac ?? "Mac") : "This iPhone")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            }
            .padding(.horizontal, 18).frame(height: 36)
            .background(Theme.active, in: Capsule())
        }
        .accessibilityLabel("Playing on \(player.onMac ? (r.mac ?? "Mac") : "this iPhone")")
        .accessibilityHint("Choose where the music plays")
    }
}

/// How far the song is: the Mac's thin bar (light on dark); drag to move in the song.
struct Progress: View {
    @Environment(Player.self) private var player
    var height: CGFloat
    var times = false
    @State private var drag: Double?
    var body: some View {
        let d = max(player.duration, 1), at = drag ?? player.position
        VStack(spacing: 4) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule().fill(Theme.fill).frame(width: max(height, g.size.width * min(1, at / d)))
                }
                .frame(height: height)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in drag = max(0, min(d, Double(v.location.x / g.size.width) * d)) }
                    .onEnded { _ in if let x = drag { player.seek(to: x) }; drag = nil })
            }
            .frame(height: max(height, 14))
            if times {
                HStack {
                    Text(time(at)); Spacer(); Text(time(player.duration))
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.dim)
            }
        }
    }
}

struct NowPlayingScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    var vis: () -> Void
    var car: () -> Void

    var body: some View {
        if let t = player.current {
            VStack(spacing: 20) {
                Capsule().fill(Theme.dim.opacity(0.5)).frame(width: 40, height: 5).padding(.top, 8)
                Spacer(minLength: 0)
                GeometryReader { g in Cover(albumID: player.currentAlbumID ?? t.albumID, size: g.size.width, corner: 6) }
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                    .scaleEffect(player.isPlaying ? 1 : 0.9)
                    .animation(.spring(duration: 0.4), value: player.isPlaying)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t.title).font(.system(size: 24, weight: .heavy)).tracking(-0.3).foregroundStyle(Theme.text).lineLimit(2)
                    (Text(t.artist).fontWeight(.semibold).foregroundColor(Theme.text) + Text(" · " + t.album).foregroundColor(Theme.dim))
                        .font(.system(size: 14)).lineLimit(1)
                    let n = library.playCount(t.id)
                    HStack(spacing: 6) {
                        Text(n == 1 ? "1 play" : "\(n) plays")
                        if player.onMac, let m = player.remote.mac { Text("· Playing on \(m)").foregroundStyle(Theme.accent) }
                    }
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Progress(height: 4, times: true)
                HStack {
                    Button { player.toggleShuffle() } label: {
                        Image(systemName: "shuffle").font(.system(size: 18, weight: .semibold)).foregroundStyle(player.shuffle ? Theme.accent : Theme.dim)
                    }
                    Spacer()
                    Button { player.previous() } label: { Image(systemName: "backward.end.fill").font(.system(size: 26)) }
                    Spacer()
                    RoundPlay(size: 72)
                    Spacer()
                    Button { player.next() } label: { Image(systemName: "forward.end.fill").font(.system(size: 26)) }
                    Spacer()
                    Button { player.repeatOne.toggle() } label: {
                        Image(systemName: "repeat.1").font(.system(size: 18, weight: .semibold)).foregroundStyle(player.repeatOne ? Theme.accent : Theme.dim)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.text)
                HStack(spacing: 12) {
                    PlayingOn()
                    Button(action: vis) {
                        HStack(spacing: 8) {
                            AlienShape().fill(Theme.accent, style: FillStyle(eoFill: true)).frame(width: 18, height: 18)
                            Text("Visualizer").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        }
                        .padding(.horizontal, 18).frame(height: 36)
                        .background(Theme.active, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button(action: car) {
                        Image(systemName: "car.fill").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                            .frame(width: 48, height: 36).background(Theme.active, in: Capsule())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Car mode")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 16)
            .background(Theme.bg.ignoresSafeArea())
            .presentationDragIndicator(.hidden)
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}
