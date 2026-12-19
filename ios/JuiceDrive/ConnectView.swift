import SwiftUI

/// First run: point the app at the JuiceBar server on the Mac.
struct ConnectView: View {
    @EnvironmentObject private var connection: Connection
    @State private var server = ""
    @State private var token = ""
    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "externaldrive.connected.to.line.below.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(Palette.accent)
                        Text("Connect to your Mac")
                            .font(.app(26, weight: .semibold))
                        Text("JuiceDrive reads your JuiceFS files through the server that runs next to JuiceBar on your Mac.")
                            .font(.app(15))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
                Section {
                    TextField("my-mac.tailnet.ts.net", text: $server)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Access token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Server")
                } footer: {
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            Spacer()
                            if connecting { ProgressView() } else { Text("Connect").font(.app(17, weight: .semibold)) }
                            Spacer()
                        }
                    }
                    .disabled(server.isEmpty || token.isEmpty || connecting)
                }
                Section("On your Mac") {
                    SetupStep(number: 1, text: "Start the server from the juicebar folder: `node web/server.mjs`")
                    SetupStep(number: 2, text: "Copy the token it prints, or read it from `~/.juicefs/juiceweb-token`.")
                    SetupStep(number: 3, text: "Make it reachable from your phone with Tailscale: `tailscale serve --bg 8787`, then use your Mac's `ts.net` name above. On your home Wi-Fi only, start it with `JUICEWEB_HOST=0.0.0.0` and enter the Mac's IP with `:8787`.")
                }
            }
            .font(.app(16))
            .onAppear { if server.isEmpty { server = connection.serverURL } }
        }
    }

    private func connect() async {
        connecting = true
        defer { connecting = false }
        do {
            try await connection.connect(server: server, token: token)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct SetupStep: View {
    let number: Int
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.app(13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Palette.accent, in: Circle())
            Text(text).font(.app(15))
        }
        .padding(.vertical, 2)
    }
}

struct SettingsView: View {
    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var drive: DriveModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    LabeledContent("Address", value: connection.serverURL)
                    StorageMeter(usage: drive.usage).padding(.vertical, 6)
                }
                Section {
                    Button("Disconnect", role: .destructive) {
                        connection.disconnect()
                        dismiss()
                    }
                } footer: {
                    Text("Removes the access token from this device. Your files stay on the Mac.")
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
