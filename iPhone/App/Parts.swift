import SwiftUI
import ImageIO

/// The Mac app's alien (web/alien.svg): round head, two almond eyes cut out.
struct AlienShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: .init(x: 50, y: 8))
        p.addCurve(to: .init(x: 88, y: 42), control1: .init(x: 74, y: 8), control2: .init(x: 88, y: 23))
        p.addCurve(to: .init(x: 57, y: 90), control1: .init(x: 88, y: 61), control2: .init(x: 72, y: 81))
        p.addCurve(to: .init(x: 43, y: 90), control1: .init(x: 53, y: 92.4), control2: .init(x: 47, y: 92.4))
        p.addCurve(to: .init(x: 12, y: 42), control1: .init(x: 28, y: 81), control2: .init(x: 12, y: 61))
        p.addCurve(to: .init(x: 50, y: 8), control1: .init(x: 12, y: 23), control2: .init(x: 26, y: 8))
        p.closeSubpath()
        p.move(to: .init(x: 22, y: 44))
        p.addCurve(to: .init(x: 46, y: 60), control1: .init(x: 31, y: 40), control2: .init(x: 45, y: 46))
        p.addCurve(to: .init(x: 22, y: 44), control1: .init(x: 36, y: 62), control2: .init(x: 23, y: 56))
        p.closeSubpath()
        p.move(to: .init(x: 78, y: 44))
        p.addCurve(to: .init(x: 54, y: 60), control1: .init(x: 69, y: 40), control2: .init(x: 55, y: 46))
        p.addCurve(to: .init(x: 78, y: 44), control1: .init(x: 64, y: 62), control2: .init(x: 77, y: 56))
        p.closeSubpath()
        let s = min(r.width, r.height) / 100
        return p.applying(CGAffineTransform(translationX: r.midX - 50 * s, y: r.midY - 50 * s).scaledBy(x: s, y: s))
    }
}

/// The playing song's mark in lists: the alien, spinning and wobbling like the Mac's
/// (app.css waFace, every 8 seconds) while it plays, still when paused.
struct Alien: View {
    var moving: Bool
    private struct Pose { var turn = 0.0; var sx = 1.0; var sy = 1.0 }
    var body: some View {
        let shape = AlienShape().fill(.foreground, style: FillStyle(eoFill: true))
        if moving {
            shape.keyframeAnimator(initialValue: Pose(), repeating: true) { v, p in
                v.scaleEffect(x: p.sx, y: p.sy).rotationEffect(.degrees(p.turn))
            } keyframes: { _ in
                KeyframeTrack(\.turn) {
                    LinearKeyframe(0, duration: 2.4)
                    CubicKeyframe(360, duration: 1.0)
                    LinearKeyframe(360, duration: 4.6)
                }
                KeyframeTrack(\.sx) {
                    LinearKeyframe(1, duration: 3.6); CubicKeyframe(1.25, duration: 0.32); CubicKeyframe(0.75, duration: 0.24)
                    CubicKeyframe(1.15, duration: 0.24); CubicKeyframe(0.95, duration: 0.16); CubicKeyframe(1, duration: 0.16)
                    LinearKeyframe(1, duration: 0.32); CubicKeyframe(0.75, duration: 0.32); CubicKeyframe(1.25, duration: 0.16)
                    CubicKeyframe(1, duration: 0.3); LinearKeyframe(1, duration: 2.18)
                }
                KeyframeTrack(\.sy) {
                    LinearKeyframe(1, duration: 3.6); CubicKeyframe(0.75, duration: 0.32); CubicKeyframe(1.25, duration: 0.24)
                    CubicKeyframe(0.85, duration: 0.24); CubicKeyframe(1.05, duration: 0.16); CubicKeyframe(1, duration: 0.16)
                    LinearKeyframe(1, duration: 0.32); CubicKeyframe(1.25, duration: 0.32); CubicKeyframe(0.75, duration: 0.16)
                    CubicKeyframe(1, duration: 0.3); LinearKeyframe(1, duration: 2.18)
                }
            }
        } else {
            shape
        }
    }
}

/// Album covers, shrunk once and kept in memory.
final class Covers {
    static let shared = Covers()
    private let cache = NSCache<NSString, UIImage>()
    func image(_ url: URL, px: Int) -> UIImage? {
        let key = "\(url.lastPathComponent)@\(px)" as NSString
        if let i = cache.object(forKey: key) { return i }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: px, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        let i = UIImage(cgImage: cg)
        cache.setObject(i, forKey: key)
        return i
    }
}

struct Cover: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    var albumID: String
    var size: CGFloat
    var corner: CGFloat = 6
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                AlienShape().fill(.secondary.opacity(0.35), style: FillStyle(eoFill: true)).padding(size * 0.28)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        // Again when it gets its size (a GeometryReader's first is 0) and when the Mac sends a cover.
        .task(id: "\(albumID)|\(Int(size / 50))|\(image == nil ? player.remote.artCount : -1)") {
            guard size > 0 else { return }
            let url = library.artwork(albumID), px = Int(size * 3)
            image = await Task.detached(priority: .userInitiated) { Covers.shared.image(url, px: px) }.value
        }
    }
}

func time(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s.rounded(.down))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}

/// One song in a list, as the Mac's rows: zebra stripes, the title (the alien before it, and in
/// blue, when it's the one playing; moving while it plays), the artist, the time and the plays.
struct SongRow: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    var track: Track
    var index: Int
    var showArtist = true
    var showCover = false

    var body: some View {
        let now = player.current?.id == track.id
        HStack(spacing: 10) {
            if showCover { Cover(albumID: track.albumID, size: 36, corner: 3) }
            HStack(spacing: 6) {
                if now { Alien(moving: player.isPlaying).frame(width: 13, height: 13).foregroundStyle(Theme.accent) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 15)).lineLimit(1).foregroundStyle(now ? Theme.accent : Theme.text)
                    if showArtist { Text(track.artist).font(.system(size: 13)).foregroundStyle(Theme.dim).lineLimit(1) }
                }
            }
            Spacer(minLength: 8)
            Text(time(track.duration)).font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.dim)
            let n = library.playCount(track.id)
            Text(n > 0 ? "\(n)" : "").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.dim.opacity(0.8))
                .frame(width: 30, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: showArtist || showCover ? 48 : 40)
        .background(index % 2 == 1 ? Theme.zebra : .clear)
        .contentShape(Rectangle())
    }
}

/// Column names over a list of songs (the Mac's: Title … Time Plays).
struct SongHeader: View {
    var body: some View {
        HStack {
            Text("Title"); Spacer(); Text("Time"); Text("Plays").frame(width: 40, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.dim)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.zebra).frame(height: 1) }
    }
}

/// The alien on the playing album's cover (the Mac's badge): a dark disc, the alien in white.
struct NowBadge: View {
    var moving: Bool
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.55))
            Alien(moving: moving).foregroundStyle(.white).padding(7)
        }
        .frame(width: 30, height: 30)
        .padding(6)
    }
}
