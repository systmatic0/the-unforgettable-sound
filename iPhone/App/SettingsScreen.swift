import SwiftUI
import UniformTypeIdentifiers

/// Settings (the gear): the iCloud folder play counts go through, and Last.fm.
struct SettingsScreen: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        let cloud = library.cloud, lf = library.scrobbler
        NavigationStack {
            Form {
                Section { NavigationLink("Car Mode") { CarSetup() } } footer: { Text("Places to drive to and people to call, for the car screen's menu.") }
                Section {
                    if cloud.connected {
                        LabeledContent("Folder", value: cloud.root?.lastPathComponent ?? "")
                        if let d = cloud.lastSent { LabeledContent("Listens sent", value: d.formatted(.relative(presentation: .named))) }
                        Button("Disconnect", role: .destructive) { cloud.disconnect(); cloud.tellMac() }
                    } else {
                        Button("Connect iCloud Folder…") { picking = true }
                    }
                    if let p = cloud.problem { Text(p).foregroundStyle(.red).font(.footnote) }
                } header: {
                    Text("Play counts")
                } footer: {
                    Text(cloud.connected
                         ? "Listens on this iPhone go to the library in iCloud Drive, and your Macs' come from there: play counts are the same everywhere."
                         : "Pick \u{201C}The Unforgettable Sound\u{201D} in iCloud Drive (the folder with Library and Music in it). Then play counts are the same here and on your Macs, without the cable.")
                }
                Section {
                    if let u = lf.user {
                        LabeledContent("Scrobbling as", value: u)
                        LabeledContent("Waiting to send", value: "\(lf.waiting)")
                        if let d = lf.lastSent { LabeledContent("Last sent", value: d.formatted(.relative(presentation: .named))) }
                    } else {
                        Text("Connect to Last.fm on the Mac, then sync this iPhone once: it scrobbles with the same account.")
                            .foregroundStyle(.secondary)
                        if lf.waiting > 0 { LabeledContent("Waiting to send", value: "\(lf.waiting)") }
                    }
                    if let p = lf.problem { Text(p).foregroundStyle(.red).font(.footnote) }
                } header: {
                    Text("Last.fm")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { r in
                if case .success(let u) = r, cloud.pick(u) {
                    cloud.tellMac()
                    library.share()
                }
            }
        }
    }
}

/// The opening, a little longer than iOS's own launch screen (the same: black, the white alien).
struct Splash: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AlienShape().fill(.white, style: FillStyle(eoFill: true)).frame(width: 128, height: 128)
        }
    }
}
