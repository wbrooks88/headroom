import SwiftUI
import AppKit
import ServiceManagement

@MainActor
struct SettingsView: View {
    @ObservedObject var vm: HUDViewModel
    let done: () -> Void

    @AppStorage(SettingsKey.ollamaPort) private var ollamaPort = 11434
    @AppStorage(SettingsKey.lmStudioPort) private var lmStudioPort = 1234
    @AppStorage(SettingsKey.mlxPort) private var mlxPort = 8080
    @AppStorage(SettingsKey.mlxPath) private var mlxPath = MLXSupport.defaultExecutablePath
    @AppStorage(SettingsKey.mlxExtraArguments) private var mlxExtraArguments = ""
    @AppStorage(SettingsKey.hfCachePath) private var hfCachePath = MLXSupport.defaultCachePath
    @AppStorage(SettingsKey.reserveGB) private var reserveGB = 4

    @State private var token = LMStudioToken.value
    @State private var tokenSaved = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    init(vm: HUDViewModel, done: @escaping () -> Void) {
        _vm = ObservedObject(wrappedValue: vm)
        self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Settings").font(.headline)

            SettingsHeading(title: "PORTS")
            portRow("Ollama", value: $ollamaPort)
            portRow("LM Studio", value: $lmStudioPort)
            portRow("MLX server", value: $mlxPort)

            Divider()
            SettingsHeading(title: "LM STUDIO")
            HStack {
                SecureField("API token, only if auth is on", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: token) { _ in tokenSaved = false }
                Button(tokenSaved ? "Saved" : "Save") {
                    LMStudioToken.save(token)
                    tokenSaved = true
                    Task { await vm.refresh() }
                }
            }

            Divider()
            SettingsHeading(title: "MLX")
            textRow("mlx_lm.server path", text: $mlxPath)
            textRow("Extra server arguments", text: $mlxExtraArguments)
            textRow("Hugging Face cache", text: $hfCachePath)
            Button("Open MLX server log") {
                _ = NSWorkspace.shared.open(MLXSupport.logURL)
            }
            .buttonStyle(.link)
            .font(.caption)

            Divider()
            SettingsHeading(title: "MEMORY")
            Stepper("Keep \(reserveGB) GB free for macOS", value: $reserveGB, in: 1...64)
                .font(.callout)

            Divider()
            Toggle("Launch at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { newValue in
                    setLaunchAtLogin(newValue)
                }
            if let loginError = loginError {
                Text(loginError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Quit Headroom") {
                    NSApp.terminate(nil)
                }
                Spacer()
                Button("Done") {
                    Task { await vm.refresh(rescanCache: true) }
                    done()
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
            .padding(.top, 4)
        }
    }

    private func portRow(_ title: String, value: Binding<Int>) -> some View {
        HStack {
            Text(title).font(.callout)
            Spacer()
            TextField(title, value: value, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
                .labelsHidden()
        }
    }

    private func textRow(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let isEnabled = SMAppService.mainApp.status == .enabled
        guard enabled != isEnabled else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct SettingsHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
    }
}
