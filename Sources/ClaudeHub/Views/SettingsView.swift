import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var model: HubModel
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var login = Box(SMAppService.mainApp.status == .enabled)
    @StateObject private var hook = Box(HookStatus.installed())
    @StateObject private var hookMsg = Box<String?>(nil)

    private var launchBinding: Binding<Bool> {
        Binding(get: { login.v }, set: { on in
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("ClaudeHub login item error: \(error)")
            }
            login.v = SMAppService.mainApp.status == .enabled
        })
    }

    var body: some View {
        Form {
            Section("Display") {
                Picker("Menu bar shows", selection: $settings.menuBarMetric) {
                    ForEach(MenuBarMetric.allCases) { Text($0.label).tag($0) }
                }
                Picker("Theme", selection: $settings.theme) {
                    ForEach(ThemeChoice.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Notifications") {
                Toggle("When a session needs input", isOn: $settings.notifyNeedsInput)
                Toggle("When a session finishes", isOn: $settings.notifyDone)
                Picker("Sound", selection: $settings.sound) {
                    ForEach(SoundChoice.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Mirror Claude Desktop notifications", isOn: $settings.mirrorDesktop)
            }
            Section("System") {
                Toggle("Launch at login", isOn: launchBinding)
                LabeledContent("Claude Code hooks") {
                    if hook.v {
                        Text("Installed ✓").foregroundStyle(.secondary)
                    } else {
                        Button("Install") {
                            hookMsg.v = HookStatus.install()
                            hook.v = HookStatus.installed()
                        }
                    }
                }
                if let m = hookMsg.v { Text(m).font(.caption).foregroundStyle(.secondary) }
                LabeledContent("Full Disk Access") {
                    if model.desktop.dbReadable {
                        Text("Granted ✓").foregroundStyle(.secondary)
                    } else {
                        Button("Open System Settings") { DesktopService.openFullDiskAccessSettings() }
                    }
                }
                LabeledContent("Hidden rows") {
                    Button("Unhide all (\(settings.hidden.count))") { settings.hidden.removeAll() }
                        .disabled(settings.hidden.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum HookStatus {
    static let hookPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/hooks/claudehub-hook.sh").path
    static let settingsPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json").path

    static func installed() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: hookPath),
              let s = try? String(contentsOfFile: settingsPath, encoding: .utf8) else { return false }
        return s.contains("claudehub-hook.sh")
    }

    /// Runs the bundled install-hooks.sh with the bundled hook script.
    static func install() -> String {
        guard let script = Bundle.main.path(forResource: "install-hooks", ofType: "sh"),
              let hook = Bundle.main.path(forResource: "claudehub-hook", ofType: "sh") else {
            return "Install scripts missing from the app bundle — run scripts/install-hooks.sh"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script, hook]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return "Failed: \(error.localizedDescription)" }
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
