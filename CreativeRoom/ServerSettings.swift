import SwiftUI

struct ServerSettings: View {
    @ObservedObject private var sync = ServerSync.shared
    @State private var address = ""
    @State private var key = ""
    @State private var connecting = false
    @State private var copied = false
    @State private var error: String?
    @State private var disconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let server = sync.server {
                Label(sync.online ? "Connected" : "Offline · retrying", systemImage: sync.online ? "checkmark.circle.fill" : "arrow.clockwise")
                    .foregroundStyle(sync.online ? Color.green : Color.secondary)
                Text(server.address.absoluteString).textSelection(.enabled)
                if sync.online, let address = sync.publicAddress {
                    Divider()
                    Label("Public address", systemImage: "globe").font(.headline)
                    Text(address.absoluteString).textSelection(.enabled).font(.callout)
                    Button(copied ? "Address copied" : "Copy public address") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(address.absoluteString, forType: .string)
                    }.onChange(of: address) { copied = false }
                    Text("Send the access key separately. Each key grants access to the entire library.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                } else if sync.online && sync.waitingForTunnel {
                    Label("Waiting for a public address…", systemImage: "globe").foregroundStyle(.secondary)
                }
                Text("New projects and documents are saved on this Mac and shared with everyone on this server. Open the same design in All designs to edit together.")
                ViewThatFits {
                    HStack { controls(server) }
                    VStack(alignment: .leading) { controls(server) }
                }
            } else {
                Text("Connect a trusted team server. Everyone with a key can see and edit all new projects and documents. Copies stay on this Mac. Existing files stay private until you share them.")
                TextField("Server address", text: $address, prompt: Text("https://studio.example.com"))
                SecureField("Access key", text: $key)
                HStack {
                    Button(connecting ? "Connecting…" : "Connect") {
                        connecting = true
                        error = nil
                        Task {
                            defer { connecting = false }
                            do {
                                try await sync.connect(ProjectServer(address: address, token: key))
                                key = ""
                            } catch { self.error = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent).disabled(connecting || address.isEmpty || key.isEmpty)
                    Text("Key saved in Keychain").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let problem = error ?? sync.error {
                Text(problem).foregroundStyle(.orange).textSelection(.enabled)
            }
        }.fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Disconnect this Mac and remove the key from Keychain?", isPresented: $disconnect) {
            Button("Disconnect", role: .destructive) {
                do { try sync.disconnect() } catch { self.error = error.localizedDescription }
            }
        } message: { Text("Local files stay on this Mac. Pending changes will wait until you reconnect to this server.") }
    }
    @ViewBuilder private func controls(_ server: ProjectServer) -> some View {
        Button("Dashboard") { NSWorkspace.shared.open(server.address) }
        Button("Sync now") { sync.refresh() }
        Button("Disconnect…") { disconnect = true }
    }
}

struct SyncLabel: View {
    @ObservedObject private var sync = ServerSync.shared
    let url: URL
    var body: some View {
        if let status = sync.status(url) {
            Label(status, systemImage: status == "Synced up" ? "checkmark.icloud" : "arrow.triangle.2.circlepath")
                .font(.caption).foregroundStyle(status == "Synced up" ? Color.green : Color.secondary)
        }
    }
}
