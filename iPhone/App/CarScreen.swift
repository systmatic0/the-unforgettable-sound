import ContactsUI
import CoreLocation
import CoreMotion
import SwiftUI

/// Car mode: the song across the whole phone, on its side, with buttons big enough to hit
/// without looking. The background takes the cover's colour; bottom right, one button for
/// everything else: a menu slides in with places to drive to, what's nearby and people to call.
/// The cover itself: a tap plays and pauses, a swipe changes the song.
struct CarScreen: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    #if DEBUG
    @State private var setup = ProcessInfo.processInfo.environment["UTS_DEMO"]?.contains("|setup") == true
    #else
    @State private var setup = false
    #endif
    #if DEBUG
    @State private var menu = ProcessInfo.processInfo.environment["UTS_DEMO"]?.contains("|menu") == true
    #else
    @State private var menu = false
    #endif
    @State private var colour = CarColour.plain
    @State private var speed = Speed()
    private let car = CarShortcuts.shared

    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: [colour.back, colour.deep], startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(spacing: 24) {
                    cover(min(g.size.height * 0.64, g.size.width * 0.34))
                    song.padding(.top, 14).padding(.bottom, 20)
                    menuButton.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 16)
                }
                .padding(.leading, max(g.safeAreaInsets.leading, 20))
                .padding(.trailing, 12)                  // (out to the edge of the screen)
                .accessibilityHidden(menu)
                if menu {
                    Color.black.opacity(0.45).contentShape(Rectangle()).onTapGesture { show(false) }
                        .accessibilityHidden(true).transition(.opacity)
                    panel(width: min(380, g.size.width * 0.52))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.move(edge: .trailing))
                }
            }
            .frame(width: g.size.width + g.safeAreaInsets.leading + g.safeAreaInsets.trailing)
            .offset(x: -g.safeAreaInsets.leading)
        }
        .ignoresSafeArea(edges: .vertical)
        .background(colour.deep.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .animation(.easeInOut(duration: 0.6), value: colour)
        .task(id: "\(albumID)|\(player.remote.artCount)") {
            let url = library.artwork(albumID)
            colour = await Task.detached { CarColour.of(url) }.value
        }
        // Only this screen is on its side: the setup (and the contacts it opens) is upright.
        .onChange(of: setup) { _, on in if on { Turn.upright() } else { Turn.sideways() } }
        .fullScreenCover(isPresented: $setup) { NavigationStack { CarSetup().toolbar { Button("Done") { setup = false } } } }
        .onAppear { if setup { Turn.upright() } else { Turn.sideways() }; UIApplication.shared.isIdleTimerDisabled = true; speed.start() }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.environment["UTS_DEMO"]?.contains("|flip") == true else { return }
            try? await Task.sleep(for: .seconds(3)); setup = true
            try? await Task.sleep(for: .seconds(8)); setup = false
        }
        #endif
        .onDisappear { Turn.upright(); UIApplication.shared.isIdleTimerDisabled = false; speed.stop() }
        .onChange(of: phase) { _, p in if p == .active { speed.start() } else if p == .background { speed.stop() } }
    }

    private var albumID: String { player.currentAlbumID ?? "" }

    // MARK: The cover

    private func cover(_ side: CGFloat) -> some View {
        Cover(albumID: albumID, size: side, corner: 12)
            .id(albumID)
            .transition(.opacity)
            .overlay {
                if !player.isPlaying, player.current != nil {
                    Image(systemName: "pause.fill").font(.system(size: 60, weight: .bold)).shadow(radius: 12).opacity(0.9)
                }
            }
            .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
            .contentShape(Rectangle())
            .onTapGesture { playPause() }
            .gesture(DragGesture(minimumDistance: 40).onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                if v.translation.width < 0 { player.next() } else { player.previous() }
                buzz()
            })
            .accessibilityHidden(true)                   // (the buttons do the same)
    }

    // MARK: The song and its buttons

    private var song: some View {
        let t = player.current
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                round("chevron.down", "Close car mode") { dismiss() }
                TimelineView(.everyMinute) { c in
                    Text(c.date, format: .dateTime.hour().minute()).font(.system(size: 22, weight: .bold).monospacedDigit())
                }
                Button { speed.turn(!speed.on); buzz() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gauge.with.needle").font(.system(size: 17, weight: .semibold))
                        if speed.on { Text(speed.text).font(.system(size: 22, weight: .bold).monospacedDigit()) }
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .foregroundStyle(speed.on ? .white : .white.opacity(0.5))
                .accessibilityLabel(speed.on ? "Speed \(speed.text)" : "Show speed")
                Spacer()
            }
            .frame(height: 44)
            Spacer(minLength: 4)
            Text(t?.title ?? "Not Playing").font(.system(size: 30, weight: .heavy)).tracking(-0.4)
                .lineLimit(2).minimumScaleFactor(0.7)
            Text(t?.artist ?? "Press play to shuffle all songs").font(.system(size: 20, weight: .semibold)).foregroundStyle(colour.bright)
                .lineLimit(1).minimumScaleFactor(0.8).padding(.top, 2)
            Text(t?.album ?? " ").font(.system(size: 16)).foregroundStyle(.white.opacity(0.7)).lineLimit(1).padding(.top, 1)
            Spacer(minLength: 4)
            CarProgress()
            Spacer(minLength: 4)
            HStack(spacing: 0) {
                Button { player.toggleShuffle(); buzz() } label: {
                    Image(systemName: "shuffle").font(.system(size: 25, weight: .bold))
                        .foregroundStyle(player.shuffle ? colour.deep : .white)
                        .frame(width: 58, height: 58)
                        .background(player.shuffle ? AnyShapeStyle(colour.bright) : AnyShapeStyle(.white.opacity(0.12)), in: Circle())
                }
                .disabled(player.onMac)                  // (the Mac has its own order)
                .opacity(player.onMac ? 0.3 : 1)
                .accessibilityLabel("Shuffle").accessibilityValue(player.shuffle ? "On" : "Off")
                Spacer(minLength: 6)
                skip("backward.end.fill", "Previous song") { player.previous() }
                Spacer(minLength: 6)
                Button { playPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 38, weight: .bold)).foregroundStyle(colour.deep)
                        .offset(x: player.isPlaying ? 0 : 3)
                        .frame(width: 88, height: 88).background(.white, in: Circle())
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Spacer(minLength: 6)
                skip("forward.end.fill", "Next song") { player.next() }
            }
        }
        .buttonStyle(CarPress())
    }

    private func skip(_ icon: String, _ name: String, _ go: @escaping () -> Void) -> some View {
        Button { go(); buzz() } label: {
            Image(systemName: icon).font(.system(size: 34, weight: .bold)).frame(width: 74, height: 88).contentShape(Rectangle())
        }
        .accessibilityLabel(name)
    }

    private func playPause() {
        if player.current == nil, !player.onMac {        // nothing yet: everything, shuffled
            guard !library.songs.isEmpty else { return }
            player.shuffle = true
            player.play(library.songs, from: Int.random(in: library.songs.indices))
        } else { player.toggle() }
        buzz()
    }

    // MARK: The menu: where to drive, what's nearby, who to call

    private func show(_ on: Bool) { withAnimation(.spring(duration: 0.35, bounce: 0.1)) { menu = on } }

    private var menuButton: some View {
        Button { buzz(); show(true) } label: {
            Image(systemName: "location.fill").font(.system(size: 32, weight: .semibold))
                .frame(width: 88, height: 96)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        }
        .buttonStyle(CarPress())
        .accessibilityLabel("Navigation and calls")
    }

    private func panel(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    heading("Drive to")
                    Spacer()
                    round("pencil", "Edit shortcuts") { show(false); setup = true }
                    round("xmark", "Close menu") { show(false) }
                }
                HStack(spacing: 8) {
                    row("house.fill", "Home", car.home.isEmpty ? nil : "Drive home") { car.drive(to: car.home) }
                    row("briefcase.fill", "Work", car.work.isEmpty ? nil : "Drive to work") { car.drive(to: car.work) }
                }
                ForEach(car.places.filter { !$0.address.isEmpty }) { p in
                    row("mappin.and.ellipse", p.title, "Drive to \(p.title)") { car.drive(to: p.address) }
                }
                heading("Nearby").padding(.top, 8)
                HStack(spacing: 8) {
                    near("fuelpump.fill", "Fuel", "gas station")
                    near("parkingsign", "Parking", "parking")
                    near("fork.knife", "Food", "restaurants")
                }
                heading("Call").padding(.top, 8)
                if car.people.isEmpty { row("phone.fill", "Choose who to call", nil) {} }
                ForEach(car.people) { p in row("phone.fill", p.name, "Call \(p.name)") { car.call(p) } }
            }
            .padding(.leading, 16).padding(.trailing, 20).padding(.vertical, 14)
        }
        .scrollIndicators(.hidden)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(colour.deep)
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.12)).frame(width: 1) }
        .buttonStyle(CarPress())
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { v in        // pushed back to the right
            if v.translation.width > 60, abs(v.translation.width) > abs(v.translation.height) { show(false) }
        })
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { show(false) }
    }

    private func heading(_ t: String) -> some View {
        Text(t).font(.system(size: 17, weight: .bold)).foregroundStyle(colour.bright).accessibilityAddTraits(.isHeader)
    }

    /// One that isn't set up yet (nothing spoken) is dim, and opens the setup.
    private func row(_ icon: String, _ name: String, _ spoken: String?, _ go: @escaping () -> Void) -> some View {
        Button { buzz(); show(false); if spoken != nil { go() } else { setup = true } } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 22, weight: .semibold)).frame(width: 32)
                Text(name).font(.system(size: 20, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).frame(height: 62)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .opacity(spoken == nil ? 0.5 : 1)
        }
        .accessibilityLabel(spoken ?? "Set up \(name)")
    }

    private func near(_ icon: String, _ name: String, _ what: String) -> some View {
        Button { buzz(); show(false); car.find(what) } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 22, weight: .semibold))
                Text(name).font(.system(size: 15, weight: .semibold))
            }
            .frame(maxWidth: .infinity).frame(height: 72)
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .accessibilityLabel("Find \(name.lowercased()) nearby")
    }

    private func round(_ icon: String, _ name: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            Image(systemName: icon).font(.system(size: 18, weight: .bold)).frame(width: 44, height: 44).background(.white.opacity(0.12), in: Circle())
        }
        .buttonStyle(CarPress()).accessibilityLabel(name)
    }

    private func buzz() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
}

private struct CarPress: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed ? 0.92 : 1).opacity(c.isPressed ? 0.7 : 1).animation(.easeOut(duration: 0.12), value: c.isPressed)
    }
}

/// How far the song is. Drag to move in the song (a wide strip to catch it with).
private struct CarProgress: View {
    @Environment(Player.self) private var player
    @State private var drag: Double?
    var body: some View {
        let d = max(player.duration, 1), at = drag ?? player.position
        VStack(spacing: 0) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white).frame(width: max(8, g.size.width * min(1, max(0, at / d))))
                }
                .frame(height: 8)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 8)
                    .onChanged { v in drag = max(0, min(d, Double(v.location.x / max(g.size.width, 1)) * d)) }
                    .onEnded { _ in if let x = drag { player.seek(to: x) }; drag = nil })
            }
            .frame(height: 32)
            HStack { Text(time(at)); Spacer(); Text(time(player.duration)) }
                .font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.75))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Song position")
        .accessibilityValue("\(time(at)) of \(time(player.duration))")
        .accessibilityAdjustableAction { a in player.seek(to: max(0, min(d, player.position + (a == .increment ? 15 : -15)))) }
    }
}

/// The cover's strongest colour: dark for the background, light for the artist.
struct CarColour: Equatable {
    var back, deep, bright: Color
    static let plain = CarColour(hue: 0.6, sat: 0.3)
    init(hue: Double, sat: Double) {
        back = Color(hue: hue, saturation: sat * 0.85, brightness: 0.34)
        deep = Color(hue: hue, saturation: sat * 0.9, brightness: 0.11)
        bright = Color(hue: hue, saturation: min(sat, 1) * 0.45, brightness: 1)
    }
    static func of(_ url: URL) -> CarColour {
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let img = Covers.shared.image(url, px: 64)?.cgImage,
              let c = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return plain }
        c.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        // Twelve hues, each pixel counting for how colourful and bright it is.
        var weight = [Double](repeating: 0, count: 12), hues = weight, sats = weight
        for i in stride(from: 0, to: px.count, by: 4) {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0
            UIColor(red: CGFloat(px[i]) / 255, green: CGFloat(px[i + 1]) / 255, blue: CGFloat(px[i + 2]) / 255, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: nil)
            let w = Double(s * s * b), k = min(11, Int(h * 12))
            weight[k] += w; hues[k] += Double(h) * w; sats[k] += Double(s) * w
        }
        guard let k = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[k] > 4 else { return CarColour(hue: 0.6, sat: 0.08) }   // a grey cover
        return CarColour(hue: hues[k] / weight[k], sat: min(0.9, sats[k] / weight[k]))
    }
}

// MARK: Shortcuts: kept on this iPhone only

@Observable final class CarShortcuts {
    static let shared = CarShortcuts()
    struct Person: Codable, Identifiable, Equatable {
        var id = UUID()
        var name: String, number: String
    }
    struct Place: Codable, Identifiable, Equatable {
        var id = UUID()
        var name = "", address = ""
        var title: String { name.isEmpty ? address : name }
    }
    static let most = 4
    var home = UserDefaults.standard.string(forKey: "carHome") ?? "" { didSet { UserDefaults.standard.set(home, forKey: "carHome") } }
    var work = UserDefaults.standard.string(forKey: "carWork") ?? "" { didSet { UserDefaults.standard.set(work, forKey: "carWork") } }
    var people: [Person] = UserDefaults.standard.data(forKey: "carPeople").flatMap { try? JSONDecoder().decode([Person].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(people), forKey: "carPeople") }
    }

    /// More places, besides home and work.
    var places: [Place] = UserDefaults.standard.data(forKey: "carPlaces").flatMap { try? JSONDecoder().decode([Place].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(places), forKey: "carPlaces") }
    }

    /// Google Maps, already navigating; Apple Maps on an iPhone without it.
    static func google(_ place: String) -> URL? {
        var c = URLComponents(string: "https://www.google.com/maps/dir/")
        c?.queryItems = [.init(name: "api", value: "1"), .init(name: "destination", value: place),
                         .init(name: "travelmode", value: "driving"), .init(name: "dir_action", value: "navigate")]
        return c?.url
    }
    static func apple(_ place: String) -> URL? {
        var c = URLComponents(string: "https://maps.apple.com/")
        c?.queryItems = [.init(name: "daddr", value: place), .init(name: "dirflg", value: "d")]
        return c?.url
    }
    /// Coordinates as Google Maps copies them, "(51.5, -0.12)", without the brackets and the space.
    static func clean(_ place: String) -> String {
        if let m = place.wholeMatch(of: /\s*\(?\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*\)?\s*/) { return "\(m.1),\(m.2)" }
        return place
    }
    func drive(to place: String) {
        let place = Self.clean(place)
        open(Self.google(place), else: Self.apple(place))
    }
    /// What's around here: fuel, parking, food.
    func find(_ what: String) {
        var g = URLComponents(string: "https://www.google.com/maps/search/"), a = URLComponents(string: "https://maps.apple.com/")
        g?.queryItems = [.init(name: "api", value: "1"), .init(name: "query", value: what)]
        a?.queryItems = [.init(name: "q", value: what)]
        open(g?.url, else: a?.url)
    }
    private func open(_ google: URL?, else apple: URL?) {
        guard let google else { return }
        UIApplication.shared.open(google, options: [.universalLinksOnly: true]) { ok in
            if !ok, let apple { UIApplication.shared.open(apple) }
        }
    }

    static func tel(_ number: String) -> URL? {
        URL(string: "tel:" + number.filter { $0.isASCII && $0.isNumber || $0 == "+" })
    }
    func call(_ p: Person) { if let u = Self.tel(p.number) { UIApplication.shared.open(u) } }
}

/// Home, work and who to call (Settings ▸ Car Mode, or a tap on an empty shortcut).
struct CarSetup: View {
    @Bindable private var car = CarShortcuts.shared
    var body: some View {
        Form {
            Section {
                LabeledContent("Home") { TextField("Address or coordinates", text: $car.home).textContentType(.fullStreetAddress).multilineTextAlignment(.trailing) }
                LabeledContent("Work") { TextField("Address or coordinates", text: $car.work).textContentType(.fullStreetAddress).multilineTextAlignment(.trailing) }
                ForEach($car.places) { $p in
                    HStack {
                        TextField("Name", text: $p.name).frame(maxWidth: 130)
                        TextField("Address or coordinates", text: $p.address).multilineTextAlignment(.trailing)
                    }
                }
                .onDelete { car.places.remove(atOffsets: $0) }
                Button("Add Place") { car.places.append(.init()) }
            } header: {
                Text("Drive to")
            } footer: {
                Text("Opens Google Maps with directions there, or Apple Maps if Google Maps isn't on this iPhone.")
            }
            Section {
                ForEach(car.people) { p in LabeledContent(p.name, value: p.number) }
                    .onDelete { car.people.remove(atOffsets: $0) }
                if car.people.count < CarShortcuts.most {
                    Button("Choose from Contacts…") { pick() }
                }
            } header: {
                Text("Call")
            } footer: {
                Text("Up to \(CarShortcuts.most) people. Swipe a person or a place left to remove it. Addresses and numbers stay on this iPhone.")
            }
        }
        .navigationTitle("Car Mode")
        .navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.environment["UTS_DEMO"]?.contains("|pick") == true else { return }
            try? await Task.sleep(for: .seconds(2)); pick()
        }
        #endif
    }
    private func pick() { ContactPicker.show { car.people.append($0) } }
}

/// iOS's own contact list: the app only gets the number that's tapped (no permission needed).
private final class ContactPicker: NSObject, CNContactPickerDelegate {
    private static var open: ContactPicker?              // (the list keeps only a weak link to it)
    private let picked: (CarShortcuts.Person) -> Void
    private init(_ picked: @escaping (CarShortcuts.Person) -> Void) { self.picked = picked }

    static func show(_ picked: @escaping (CarShortcuts.Person) -> Void) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let v = top.presentedViewController, !v.isBeingDismissed { top = v }
        let p = CNContactPickerViewController(), me = ContactPicker(picked)
        open = me
        p.delegate = me
        p.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        p.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        p.predicateForSelectionOfContact = NSPredicate(format: "phoneNumbers.@count == 1")      // one number: no need to ask which
        top.present(p, animated: true)
    }
    private func add(_ c: CNContact, _ n: CNPhoneNumber) {
        picked(.init(name: CNContactFormatter.string(from: c, style: .fullName) ?? n.stringValue, number: n.stringValue))
        Self.open = nil
    }
    func contactPicker(_ picker: CNContactPickerViewController, didSelect c: CNContact) {
        if let n = c.phoneNumbers.first?.value { add(c, n) }
    }
    func contactPicker(_ picker: CNContactPickerViewController, didSelect p: CNContactProperty) {
        if let n = p.value as? CNPhoneNumber { add(p.contact, n) }
    }
    func contactPickerDidCancel(_ picker: CNContactPickerViewController) { Self.open = nil }
}

// MARK: Speed, from GPS: only while car mode is open, and only if turned on

@Observable final class Speed: NSObject, CLLocationManagerDelegate {
    private(set) var on = UserDefaults.standard.bool(forKey: "carSpeed")
    private var mps = -1.0
    @ObservationIgnored private let gps = CLLocationManager()

    var text: String { Speed.text(mps, metric: Locale.current.measurementSystem == .metric) }
    static func text(_ mps: Double, metric: Bool) -> String {
        let unit = metric ? "km/h" : "mph"
        return mps < 0 ? "– \(unit)" : "\(Int((mps * (metric ? 3.6 : 2.23694)).rounded())) \(unit)"
    }

    override init() {
        super.init()
        gps.delegate = self
        gps.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        gps.activityType = .automotiveNavigation
    }
    func turn(_ v: Bool) {
        on = v
        UserDefaults.standard.set(v, forKey: "carSpeed")
        if v { start() } else { stop() }
    }
    func start() {
        guard on else { return }
        if gps.authorizationStatus == .notDetermined { gps.requestWhenInUseAuthorization() }
        gps.startUpdatingLocation()
    }
    func stop() { gps.stopUpdatingLocation(); mps = -1 }
    func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) { if let s = l.last?.speed { mps = s } }
    func locationManager(_ m: CLLocationManager, didFailWithError e: Error) { mps = -1 }
    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .denied || m.authorizationStatus == .restricted { on = false; UserDefaults.standard.set(false, forKey: "carSpeed") }
        else { start() }
    }
}

// MARK: Turning the screen: upright everywhere, on its side in car mode

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ a: UIApplication, supportedInterfaceOrientationsFor w: UIWindow?) -> UIInterfaceOrientationMask { Turn.now }
}

enum Turn {
    private(set) static var now: UIInterfaceOrientationMask = .portrait
    private static let motion = CMMotionManager()
    private static var leaning: UIInterfaceOrientationMask?

    /// On its side, also with iOS's rotation lock on. The lock would keep it on one side, so
    /// which way the phone lies is read from its motion sensor: never upside down in a holder.
    static func sideways() {
        to(.landscape)
        leaning = nil
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        motion.accelerometerUpdateInterval = 0.3
        motion.startAccelerometerUpdates(to: .main) { d, _ in
            guard let d else { return }
            let side = side(x: d.acceleration.x)
            if let side, side == leaning, side != now { to(side) }      // (twice in a row: not a bump)
            leaning = side
        }
    }
    static func upright() {
        motion.stopAccelerometerUpdates()
        to(.portrait)
    }
    /// Which way is up, from gravity along the phone's width (none when it's upright or flat).
    static func side(x: Double) -> UIInterfaceOrientationMask? { x < -0.7 ? .landscapeRight : x > 0.7 ? .landscapeLeft : nil }

    private static func to(_ m: UIInterfaceOrientationMask) {
        now = m
        guard let s = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for w in s.windows {
            var vc = w.rootViewController
            while let v = vc { v.setNeedsUpdateOfSupportedInterfaceOrientations(); vc = v.presentedViewController }
        }
        s.requestGeometryUpdate(.iOS(interfaceOrientations: m)) { e in NSLog("Turning the screen: \(e)") }
    }
}
