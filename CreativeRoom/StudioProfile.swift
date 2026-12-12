import SwiftUI
import ServiceManagement
import Collaboration
import ImageIO
import UniformTypeIdentifiers

struct StudioIdentity: Codable, Equatable {
    var name: String
    var username: String
    var photo: Data?
    var valid: Bool {
        if let photo {
            guard photo.count <= 65536, let source = CGImageSourceCreateWithData(photo as CFData,nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  (1...256).contains(w), (1...256).contains(h) else { return false }
        }
        return !name.isEmpty && name.count <= 64 && !username.isEmpty && username.count <= 40 &&
        (photo?.count ?? 0) <= 64 * 1024 && !(name + username).unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

final class StudioProfile: ObservableObject {
    static let shared = StudioProfile()
    private let defaults: UserDefaults
    let system: StudioIdentity
    @Published private(set) var identity: StudioIdentity
    private static let key = "studioProfile.v1"

    init(defaults: UserDefaults = .standard, system: StudioIdentity? = nil) {
        self.defaults = defaults
        let mac = system ?? Self.macIdentity()
        self.system = mac
        identity = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(StudioIdentity.self, from: $0) }.flatMap { $0.valid ? $0 : nil } ?? mac
    }

    private static func macIdentity() -> StudioIdentity {
        let name = NSFullUserName()
        return StudioIdentity(name: String((name.isEmpty ? NSUserName() : name).prefix(64)),
            username: String(NSUserName().prefix(40)),
            photo: CBUserIdentity(posixUID: getuid(), authority: .local())?.image?.tiffRepresentation.flatMap { thumbnail($0) })
    }

    static func thumbnail(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 120] as CFDictionary) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.82])
    }

    func save(_ value: StudioIdentity) {
        guard value.valid else { return }
        if value == system { defaults.removeObject(forKey: Self.key) }
        else { defaults.set(try? JSONEncoder().encode(value), forKey: Self.key) }
        identity = value
    }
}

struct StudioAvatar: View {
    let profile: StudioIdentity
    let size: CGFloat
    var body: some View {
        ZStack {
            Circle().fill(.purple.opacity(0.28))
            if let bytes = profile.photo, let image = NSImage(data: bytes) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Text(profile.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased())
                    .font(.system(size: size * 0.37, weight: .semibold))
            }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}

struct HomeAccountRow: View {
    @ObservedObject private var model = StudioProfile.shared
    var body: some View {
        Button { DocumentTabs.shared.showSettings() } label: {
            HStack(spacing: 9) {
                StudioAvatar(profile: model.identity, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.identity.name).font(.headline)
                    Text(verbatim: "@" + model.identity.username).font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1)
                Spacer()
                Image(systemName: "gearshape").font(.caption2).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Open Settings").accessibilityLabel("Open Settings for " + model.identity.name)
    }
}

private struct ProfileEditor: View {
    @ObservedObject var model: StudioProfile
    @State private var draft: StudioIdentity
    @State private var imageError = false

    init(model: StudioProfile) { self.model = model; _draft = State(initialValue: model.identity) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                StudioAvatar(profile: draft, size: 56)
                Button("Choose photo…") {
                    let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    if let data = try? Data(contentsOf: url, options: .mappedIfSafe), let image = StudioProfile.thumbnail(data) { draft.photo = image }
                    else { imageError = true }
                }
            }
            LabeledContent("Display name") { TextField("Name", text: $draft.name) }
            LabeledContent("Username") { TextField("Username", text: $draft.username) }
            Text("Your photo and name appear to people in your live sessions.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Use Mac profile") { draft = model.system }
                Spacer()
                Button("Revert") { draft = model.identity }.disabled(draft == model.identity)
                Button("Save profile") { model.save(clean); draft = model.identity }.buttonStyle(.borderedProminent).disabled(!clean.valid || clean == model.identity)
            }
        }.textFieldStyle(.roundedBorder)
            .alert("Couldn’t read that image", isPresented: $imageError) { Button("OK") {} }
    }
    private var clean: StudioIdentity {
        StudioIdentity(name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            username: draft.username.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "@")),
            photo: draft.photo)
    }
}

struct StudioSettingsPage: View {
    @AppStorage("smallNudge") private var smallNudge = 1.0
    @AppStorage("largeNudge") private var largeNudge = 10.0
    @AppStorage(StudioTheme.preference) private var theme = StudioTheme.device
    @AppStorage("creativeRoomDesignProvider") private var provider = "codex"
    @AppStorage("designProviderConnectionRevision") private var connectionRevision = 0
    @AppStorage("creativeRoomAnimateBanners") private var animateBanners = true

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    StudioBanner(artwork: .settings)
                    let columns = geo.size.width >= 750
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 18))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 18))
                    columns {
                        VStack(spacing: 18) {
                            card("Profile", "person.crop.circle") { ProfileEditor(model: .shared) }
                            card("Server", "server.rack") { ServerSettings() }
                            card("Software updates", "arrow.triangle.2.circlepath") { SoftwareUpdateSettings() }
                        }.frame(maxWidth: .infinity)
                        VStack(spacing: 18) {
                            card("Design chat", "sparkle") {
                                Picker("AI provider", selection: $provider) {
                                    ForEach(DesignProviderOption.options) { Text($0.name).tag($0.id) }
                                }
                                Divider()
                                DesignProviderSettings(provider: provider) { connectionRevision += 1 }
                                    .id(provider)
                            }
                            card("Appearance", "circle.lefthalf.filled") {
                                Picker("Theme", selection: $theme) {
                                    ForEach(StudioTheme.allCases, id: \.self) { Text($0.rawValue) }
                                }
                                Toggle("Animate banners on opening", isOn: $animateBanners)
                            }
                            card("General", "slider.horizontal.3") {
                                LoginItemSetting()
                                Divider()
                                Text("Move the selection with the arrow keys")
                                    .font(.subheadline.weight(.semibold))
                                nudgeField("Arrow key", value: $smallNudge)
                                nudgeField("Shift + arrow key", value: $largeNudge)
                            }
                        }.frame(maxWidth: .infinity)
                    }
                }
                .toggleStyle(.switch)
                .padding(25).frame(maxWidth: .infinity)
            }
        }
        .background(theme.background)
    }

    private func nudgeField(_ shortcut: String, value: Binding<Double>) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                TextField(shortcut, value: value, format: .number)
                    .frame(width: 64)
                    .accessibilityLabel("\(shortcut) movement in canvas pixels")
                Text("px").foregroundStyle(.secondary)
            }
        } label: {
            Text(shortcut)
        }
    }

    private func card<Content: View>(_ title: String, _ icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon).font(.title3.weight(.semibold))
            Divider()
            content()
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct LoginItemSetting: View {
    @State private var status = SMAppService.mainApp.status
    @State private var updating = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Open CreativeRoom at login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: { enabled in
                    updating = true
                    failure = nil
                    Task { @MainActor in
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try await SMAppService.mainApp.unregister() }
                        } catch { failure = error.localizedDescription }
                        status = SMAppService.mainApp.status
                        updating = false
                    }
                }))
                .disabled(updating)
            if status == .requiresApproval {
                Button("Allow in System Settings…") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.link)
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }
}
