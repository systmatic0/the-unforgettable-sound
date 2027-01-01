# The Unforgettable Sound

One Mac app, one library: your own music files and your Spotify library side by side. Plus an iPhone app that syncs over the cable and works as a remote.

An unofficial, personal project: it isn't made by or connected with Spotify, Apple or Last.fm. The Spotify section is Spotify's own web player (open.spotify.com) inside the app, with a custom look, and needs your own Spotify account.

## Install (Mac)

1. Download the latest zip from [Releases](../../releases) and unzip it.
2. Drag **The Unforgettable Sound** into Applications.
3. The first time, macOS will say it can't check the app (it isn't from the App Store or a paid developer account). Open it anyway: right-click the app ▸ **Open** ▸ **Open**, or System Settings ▸ Privacy & Security ▸ **Open Anyway**.
4. The intro asks for your colour and icon, your music folder, where play counts start (Last.fm, Apple Music or zero) and whether you use Spotify.

Needs macOS 14 or later (Apple Silicon or Intel). Your library is kept in iCloud Drive (`The Unforgettable Sound/Library`) if you use it, so every Mac of yours shares it; your music files stay where they are.

## Build it yourself

Needs Xcode's command line tools (Swift 5.9+).

- `./build.sh` builds `~/Applications/The Unforgettable Sound.app`.
- `./package.sh --zip` makes the release zip in `dist/` (Apple Silicon and Intel).
- **Last.fm**: the API key is in `lastfm-api-key.txt`. Scrobbling also needs the key's shared secret, which isn't in this repository: make your own free API account at last.fm/api/account/create and put its key and secret in `lastfm-api-key.txt` and `lastfm-api-secret.txt`. Without a secret, people can only look up a Last.fm user's top lists.

## iPhone app

`iPhone/` is a SwiftUI app: the albums you choose on the Mac (Devices page) are copied over the cable, and on the same Wi-Fi it can play and show what the Mac plays. There's no download for it: build it with Xcode.

1. Xcode ▸ Settings ▸ Accounts: add your Apple ID (a free one works).
2. Plug in the iPhone, unlock it, and run `iPhone/install.sh`. It finds your team, builds and installs the app (with the id `local.unforgettablesound.iphone.<your team>`).
3. On the iPhone, the first time: Settings ▸ General ▸ VPN & Device Management ▸ trust your Apple ID. Also turn on Developer Mode if it asks.
4. On the Mac: Devices ▸ Add Device ▸ your iPhone, choose albums, Sync.

With a free Apple ID the app stops opening after 7 days: run `install.sh` again (your music stays). Or run `iPhone/renew.sh --on` once: the Mac then installs it again by itself every few days, whenever the iPhone is reachable (`--off` stops it).

- **Local**: your own music files, album- and playlist-first, Winamp skin. Your Spotify playlists, albums and artists show in the same tabs (small Spotify mark); a Spotify playlist opens right here as a song list and plays in Spotify. Search covers your files, your Spotify library and all of Spotify. The heart saves any song, local or Spotify, to the app's own Liked Songs (Spotify's own Liked Songs is never changed).
- **Spotify**: open.spotify.com with the skin from `spotify-css/` (the same files the Chrome extension uses). It plays the Spotify songs, and it's where Spotify albums and artists open.

Build with `./build.sh`. It creates `~/Applications/The Unforgettable Sound.app`.
The app icon is `AppIcon.icon` (open it in Icon Composer, which comes with Xcode). `build.sh` compiles it with Xcode's `actool` into `AppIcon.compiled/` (`Assets.car`, which macOS draws in every icon style: default, dark, clear, tinted; and `AppIcon.icns` for older macOS). Without Xcode, the copies already in `AppIcon.compiled/` are used.

For another Mac, `./package.sh` makes a copy for both Apple Silicon and Intel Macs (without the test hook) at `iCloud Drive/The Unforgettable Sound/Install/The Unforgettable Sound.app` (only the latest; the one before goes to the Trash).
While developing, the app reads `web/` and `spotify-css/` straight from this folder, so ⌘R picks up edits without a rebuild.

## Where things live

| What | Where | Shared between Macs |
|---|---|---|
| Audio files | where they already are (`~/Music/…`) | no, but songs sent to iCloud will be (see roadmap) |
| Song list | `iCloud Drive/The Unforgettable Sound/Library/tracks.json` | yes |
| Playlists | `…/Library/playlists/<id>.json`, one file each | yes |
| Listens | `…/Library/plays/<this-mac>.jsonl`, append-only, one file per Mac | yes |
| Album covers | `…/Library/Artwork/<album>.jpg` | yes |
| Spotify library, Spotify songs in your playlists | `…/Library/spotify.json` | yes |
| Window, tab, queue | app preferences (`local.unforgettable-sound`) | no |

The files are arranged so that two Macs never write the same file at the same time:

- Each Mac only appends to its own listens file.
- Each playlist is its own file.
- A song's play count is its Apple Music count plus every listen in every Mac's file.

A local song counts as a listen when it reaches its end; skipping it doesn't count. The scrobbler sends these listens to Last.fm.

**Where play counts start**: asked in the intro's last step, once per library (not again on another Mac): **Last.fm** (the Last.fm page opens to log in; the import runs once you are), **Apple Music** (Apple Music's own library, read with Apple's iTunesLibrary framework, says where each song's file is, wherever the folder is: those songs are added and their play counts become the start; songs Apple Music only streams or keeps in the cloud have no file and are skipped), or **From zero**. Also on the Last.fm page until chosen, and in Settings ▸ Last.fm to do again (File ▸ Import Play Counts from Apple Music does the Apple Music one too, once there's a starting point). **Import Play Counts from Last.fm** downloads everything you've scrobbled once (`user.getTopTracks`, 1000 songs a request) and gives each song, local and Spotify, the play count of the Last.fm song with exactly its artist and title (capitals and extra spaces aside), else 0. **Start from Zero** starts every song at 0. Either is kept in `Library/play-counts.json` (so every Mac uses it), and from then on a song's count is its start plus every listen here after that moment (the plays folder, unchanged; scrobbling keeps Last.fm in step). Without a choice, counts are the listens here plus Apple Music's, as before. A song whose title differs from Last.fm's (say "Feel Good Inc. (feat. De La Soul)" for "Feel Good Inc.") gets that song's count on Last.fm: rename it and import again to get the other. (`LibraryStore.CountStart`, `Scrobbler.importCounts`, `countsHTML` in `app.js`.)

Paths under your home folder are stored as `~/…`, so a Mac with a different user name still finds them.

## Code

- `Sources/UnforgettableSound/main.swift`: window, menus, Dock menu, mini player, import flow.
- `LibraryStore.swift`: reads and writes the library files (iCloud-safe file coordination).
- `Importer.swift`: reads tags (ID3, iTunes, FLAC), album covers, and the Apple Music library (play counts, playlists).
- `Player.swift`: AVAudioEngine playback, queue, listen counting, and the FFT behind the analyzer bars.
- `LocalView.swift`: hosts `web/` and the bridge between the page and Swift.
- `SpotifyView.swift`: the Spotify section. Songs are started by Spotify's own player object in that page (`player()`, op `start`), and the app checks that they really play. If that player gave up (`dead()`; from then on it refuses every play) the page is loaded again by itself (`revive`, also every half minute when idle and after the Mac wakes).
- `IPod.swift`: iPod shuffle sync and reading back its plays.
- `Devices.swift`: added devices (Devices ▸ Add device): drives and iPods, the songs on them. `DriveSync.swift`: syncs chosen albums and playlists to a drive; only removes files it copied.
- `web/`: the local library interface (`index.html`, `app.css`, `app.js`).

## Roadmap

1. ✅ Foundation: local library, import (drag and drop, ⌘O, Apple Music play counts and playlists), albums, artists, playlists, queue, search, playback, analyzer, mini player, Spotify section, one play bar shared by both sections.
2. ✅ **Last.fm scrobbling** (`Scrobbler.swift`, sidebar ▸ Data ▸ Last.fm): connect your account on the Last.fm page (the browser opens Last.fm to allow access; the page notices by itself). Sends "now playing" and each listen; listens made offline go later (up to 14 days, Last.fm's limit). Each Mac sends only its own listens file. Local songs only: Spotify scrobbles its own. The page also lists your all-time top 50 artists, songs and albums (from Last.fm; a row opens it on last.fm). The app carries the API key (`lastfm-api-key.txt`). Scrobbling needs a key and its secret: put the secret in `lastfm-api-secret.txt` next to the key to build both in (then anyone who clicks Log in with Last.fm and allows access in the browser scrobbles; that is how it is built now). Without the secret people can only look, by username. The key and session are kept in `~/Library/Application Support/The Unforgettable Sound/lastfm.json`, not in iCloud.
3. ✅ **iCloud copies** (`ICloudMusic.swift`): copy artist or album folders from `~/Music` into `iCloud Drive/The Unforgettable Sound/Music/` with the same layout (Finder, or right-click ▸ "Copy to iCloud Music"). A song whose file is missing on a Mac plays from there, downloading from iCloud first if needed.
4. ✅ **iPod shuffle (3rd/4th gen) sync** (`IPod.swift`, the Devices page: each device a section, the iPod first, iCloud under it): choose albums and playlists with "Add to iPod", then Sync. The app copies the files, writes the shuffle's song list (`iTunesSD`), records VoiceOver names with the Mac's voice, and makes each album an iPod playlist. When the iPod is plugged in, its play counts (`iTunesStats`) are added to yours and scrobbled. The iPod's database files are backed up to `~/Library/Application Support/The Unforgettable Sound/iPod Backups` first. Plays are read from `iTunesStats` (3rd/4th gen layout, 1st/2nd gen as a fallback); still to confirm on the real iPod.
5. Spotify ideas: album- and playlist-first browsing.

## Trying the first start

`./first-run.sh` builds the app, makes a test copy of it ("UTS Test", in `~/Library/Caches/UnforgettableSound-test/`), wipes everything that copy kept and opens it: the first start, as someone who has just installed the app. Run it as often as you like. The test copy runs beside the real app and shares nothing with it: its own preferences and logins (bundle id `local.unforgettable-sound.test`), its own library in `~/Library/Application Support/The Unforgettable Sound Test` (never iCloud), no iPhone remote. Your music files are only read. `./first-run.sh --keep` opens it as you left it; `--wipe` only wipes it.

## Intro and Settings

The first start on each Mac plays an intro (`Intro.swift`, `web/intro.html`): the desktop dims, a light opens into the app's window, and you choose a colour and an icon. The very first start then asks for your music folder (added where it is), where play counts start (Last.fm: log in and choose whether to scrobble; Apple Music; or zero) and whether you use Spotify (skipped: Spotify isn't loaded until you log in, View ▸ Log In to Spotify). Settings (⌘,) changes both and plays the intro again. The colour is the accent of both sections and the visualizer; the icon is the play button while playing, the playing song's mark in lists, and the visualizer. The lists of both: `web/look.js`.

## Album covers

A click on an album's cover (its page) shows it filling the window, as large as the picture is (`art/<album>?full`); a click or any key closes it.

## Edit Info

Right-click songs (or an album) → Edit Info…, or select them and press ⌘I: title, artist, album, album artist, genre, year, track and disc number, and for one song its file name. The change goes into the audio file itself as well as the library (`TagWriter.swift`): ID3 for MP3 (2.2 tags are rewritten as 2.3), Vorbis comments for FLAC, iTunes tags for M4A. Cover art and every other tag are kept, the audio isn't touched, and the new file is swapped in only once it's fully written. A song's copy in iCloud Drive's Music folder gets the same change. Files that aren't on this Mac (or WAV/AIFF) change in the app only. With several songs selected, fields they don't share show "Mixed" and stay as they are unless you type in them. (`TrackEditing.swift`, `editInfo` in `app.js`.)

## Columns

Right-click the column titles of a song list (or Artists) to add or remove columns: Artist, Album, Album Artist, Genre, Track Number, Time, Year, Plays, Last Played, Date Added, Size, File Type. Each kind of list (Songs, albums, playlists, Spotify lists, search, queue, Artists) keeps its own; on Songs, Artists and Spotify lists a click on a title sorts by it. (`COLS` in `app.js`.)

## Visualizer

V, or View ▸ Visualizer (⌘T): fills the window and moves to the local song playing, in your Mac's colour, followed live (right-click ▸ Colours for the cover's or another) (`web/visualizer.js`, WebGL, no libraries). Esc or V closes it. It is a layer over both modes: opened in F mode it's on top of other windows, otherwise not, and F in it switches between the two without leaving it (the mode shows when it closes). Without sound (nothing playing, paused, Spotify), only an icon shows, made of the Tunnel's light: it melts outward and gathers again. Each icon has its own look: the alien the Tunnel, the wizard the Arcane (circles of runes turning around him, a star across them, sparks spiralling out), the hero the Blast (a comic-book burst of rays in halftone dots, a shockwave on each beat, a blast on the snare). A click changes how the head moves (Shift-click: back): Headbang (to the song's beats), Groove (side to side, one side per beat, for hip-hop, pop and funk), Float (a slow drift that breathes with the song, for music without a hard beat). Right-click picks the motion, the icon (alien, wizard, hero) and the colour. While it's open the window can be made very small. The icon's head bangs to the song's tempo: `Beats.swift` finds the tempo and every beat from the file. `Visualizer.swift` decodes the playing file a second time and analyses the moment being heard, 60 times a second (the audio engine's own tap only delivers 10 times a second, late). Not for Spotify songs: the app can't get at their sound.

## Terminal

The key left of 1 (ˇ on the Estonian layout, ` on US keyboards), or View ▸ Terminal, drops a terminal down over the top of the window; the same key puts it away. It opens inside the app itself (`The Unforgettable Sound.app`, wherever it was put), and runs your login shell in a real pseudo-terminal, so `claude`, vim, top and anything else work as in Terminal. The shell keeps running while the panel is hidden and is hung up when the app quits; `exit` ends it, and Return starts a new one. ⇧ with that key types as usual (~); ⌥ with it types a ` in the terminal, and elsewhere turns the Spotify skin on and off (also View ▸ Spotify Skin), which the key alone used to do. (`Terminal.swift`, `web/terminal/`: xterm.js 6, MIT, its licence beside it.)

## iPhone

`iPhone/` is a personal iPhone version of the player (SwiftUI), made to look like the Mac app: the
player bar on top, zebra-striped lists, the alien on the playing song, and the same visualizer
(`vis.html` runs `web/visualizer.js`, fed by the same `Visualizer.swift` and `Beats.swift`; `share.sh`
copies them in before each build, so edit the originals).

Music gets there over the cable, like an iPod: plug the iPhone in, add it on the Devices page
(Add device), choose albums and playlists for it (or right-click an album ▸ Add to …), and Sync
(`IPhoneSync.swift`, using Xcode's `devicectl`). Only new songs are copied; songs no longer chosen
are removed. The iPhone's listens come back with each sync, count everywhere and get scrobbled
(Last.fm takes listens up to 14 days old).

Install with `iPhone/install.sh` (needs Xcode and an Apple ID picked as Team in the project). With
a free Apple ID the app stops opening after 7 days: run it again.

### iPhone: play counts, Last.fm, remote control

- **Play counts through iCloud.** In the iPhone app, tap the gear, then "Connect iCloud Folder…", and pick *The Unforgettable Sound* in iCloud Drive. After that, the phone's listens go to `Library/plays/iPhone-….jsonl` there, and every Mac's listens are read back from there. Once this is on, the cable sync stops importing the phone's listens, so nothing is counted twice.
- **Last.fm.** The phone scrobbles its own listens with the Mac's account; the cable sync copies the login over. The Macs skip listens from the iPhone, so each one is scrobbled only once.
- **Car mode.** The car button (top right, and in Now Playing) turns the screen on its side, also with the rotation lock on: big buttons, the cover (tap: play/pause, swipe: next/previous), a clock, your speed (GPS, off until tapped), and one button for a menu that slides in: drive home, to work or to places you add (Google Maps, else Apple Maps), fuel, parking and food nearby, and up to four people to call. Set them up in Settings ▸ Car Mode; they stay on the phone. (`CarScreen.swift`)
- **Remote control.** On the same Wi-Fi, use the iPhone/computer button in the phone's player bar and pick the Mac. Play, pause, next/previous, seeking and tapping songs then control the Mac. It uses Bonjour `_uts-remote._tcp` with a key that only reaches the phone through the cable sync.
