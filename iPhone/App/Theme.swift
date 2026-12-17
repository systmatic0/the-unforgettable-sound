import SwiftUI

/// The Mac app's colours (web/app.css, --wa-*), light and dark.
enum Theme {
    private static func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> Color {
        func c(_ v: UInt32, _ a: CGFloat) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? c(dark, da) : c(light, la) })
    }
    static let bg = dyn(0xE6E6E6, 0x313131)          // the window (on the Mac: see-through, tinted)
    static let bar = dyn(0xD9D9D9, 0x3A3A3A)         // the player bar
    static let zebra = dyn(0x000000, 0xFFFFFF, 0.035, 0.035)
    static let active = dyn(0x000000, 0xFFFFFF, 0.08, 0.10)
    static let text = dyn(0x1C1C1C, 0xEBEBEB)
    static let dim = dyn(0x5C5C5C, 0xA6A6A6)
    static let accent = dyn(0x2C5FA6, 0x6B9BE0)
    static let now = dyn(0xC8D5E8, 0x36495F)         // the playing song's row
    static let fill = dyn(0x2E2E2E, 0xE8E8E8)        // progress
    static let track = dyn(0x000000, 0xFFFFFF, 0.16, 0.16)
    static let playButton = dyn(0x2E2E2E, 0xF2F2F2)  // the round play button
    static let onPlayButton = dyn(0xF2F2F2, 0x2E2E2E)
}

extension View {
    /// A page's big title, as on the Mac (bold, tight).
    func pageTitle() -> some View {
        font(.system(size: 28, weight: .heavy)).tracking(-0.4).foregroundStyle(Theme.text)
    }
}

/// A section heading: small capitals, dim (the Mac's h2.sect).
struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 13, weight: .bold)).tracking(0.8).foregroundStyle(Theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 4)
    }
}

/// Play, Shuffle and the like: grey capsules (the Mac's .btn).
struct PillButton: View {
    var title: String
    var system: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let system { Image(systemName: system).font(.system(size: 13, weight: .semibold)) }
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 18).frame(height: 36)
            .background(Theme.active, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
