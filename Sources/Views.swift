import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var mic: MicController
    @ObservedObject var mixer: Mixer
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showSettings {
                SettingsView(model: model) { showSettings = false }
            } else {
                main
            }
        }
        .padding(14)
        .frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(model.$panelCloses.dropFirst()) { _ in showSettings = false }   // always open on the volumes
    }

    @ViewBuilder private var main: some View {
        Button { mic.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: mic.muted ? "mic.slash.fill" : "mic.fill").font(.system(size: 18, weight: .semibold))
                Text(mic.bypassing ? "Allowed app listening" : mic.muted ? "Mic is muted" : "Mic is live").font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(model.hotKeyLabel).font(.system(size: 12, weight: .medium)).opacity(0.8)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .foregroundColor(mic.muted ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 10)
                .fill(mic.muted ? Color(red: 1, green: 0.12, blue: 0.12) : Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        HStack {
            Text("App volume").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
            Spacer()
            if mixer.hasChanges {
                Button("Reset all") { mixer.resetAll() }.buttonStyle(.link).font(.system(size: 11))
            }
        }

        if mixer.apps.isEmpty {
            Text("Nothing is playing audio right now.")
                .font(.system(size: 12)).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 10)
        } else {
            VStack(spacing: 10) {
                ForEach(mixer.apps) { app in AppRow(app: app, mixer: mixer) }
            }
        }

        if let problem = model.hotKeyProblem {
            Text(problem).font(.system(size: 11)).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
        }
        if let error = mixer.error {
            Text(error).font(.system(size: 11)).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
        }

        Divider()
        VStack(spacing: 0) {
            MenuRow(symbol: "gearshape.fill", title: "Settings") { showSettings = true }
            MenuRow(symbol: "power", title: "Quit Mic Drop") { NSApp.terminate(nil) }
        }
    }
}

struct AppRow: View {
    let app: AudioApp
    @ObservedObject var mixer: Mixer

    var body: some View {
        let volume = mixer.volume(app.id)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: "app.dashed").frame(width: 18, height: 18)
                }
                Text(app.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer()
                Text("\(Int((volume * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
            }
            HStack(spacing: 6) {
                Button { mixer.toggleMute(app.id) } label: {
                    Image(systemName: mixer.isMuted(app.id) ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                        .foregroundColor(mixer.isMuted(app.id) ? .red : .secondary)
                }
                .buttonStyle(.plain)
                .help(mixer.isMuted(app.id) ? "Unmute \(app.name)" : "Mute \(app.name)")
                Slider(value: Binding(get: { Double(mixer.volume(app.id)) },
                                      set: { mixer.setVolume(app.id, Float($0), fromSlider: true) }),
                       in: 0...Double(Mixer.maxGain),
                       onEditingChanged: { dragging in if !dragging { mixer.sliderReleased(app.id) } })
                    .controlSize(.small)
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: AppModel
    let back: () -> Void

    var body: some View {
        ZStack {
            Text("Settings").font(.system(size: 13, weight: .semibold))
            HStack {
                Button { back() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Back")
                Spacer()
            }
        }

        SettingsGroup(title: "Shortcut") {
            ShortcutRecorder(model: model)
        }
        SettingsGroup(title: "General") {
            SettingsToggle(symbol: "power", title: "Start at login",
                           isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Divider().padding(.leading, 30)
            SettingsToggle(symbol: "speaker.wave.2.fill", title: "Sound on mute and unmute", isOn: $model.playSound)
            if model.playSound {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 22, height: 1)
                    Text("Sound").font(.system(size: 13))
                    Spacer()
                    Picker("", selection: $model.soundStyle) {
                        ForEach(SoundStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                }
            }
            Divider().padding(.leading, 30)
            SettingsToggle(symbol: "iphone.radiowaves.left.and.right", title: "Shake if muted on a call", isOn: $model.shakeReminder)
        }

        AllowedAppsView(model: model)

        VStack(alignment: .leading, spacing: 3) {
            Text("Left-click the icon to mute. Right-click it to open this panel.")
            Text("Mic Drop \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
        }
        .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }
}

/// A titled card that holds a few settings rows.
struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(.horizontal, 10).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        }
    }
}

struct SettingsToggle: View {
    let symbol: String
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundColor(.secondary).frame(width: 22)
            Text(title).font(.system(size: 13))
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct ShortcutRecorder: View {
    @ObservedObject var model: AppModel
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "keyboard").font(.system(size: 12)).foregroundColor(.secondary).frame(width: 22)
                Text("Mute and unmute").font(.system(size: 13))
                Spacer()
                Button { recording ? stop(restore: true) : start() } label: {
                    Text(recording ? "Press new keys…" : model.hotKeyLabel)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(recording ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.1)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(recording ? Color.accentColor : Color.primary.opacity(0.15)))
                }
                .buttonStyle(.plain).help("Click, then press the new shortcut")
            }
            if let message {
                Text(message).font(.system(size: 11)).foregroundColor(.red).padding(.leading, 30)
            } else if recording {
                Text("Esc cancels.").font(.system(size: 11)).foregroundColor(.secondary).padding(.leading, 30)
            }
        }
        .onDisappear { if recording { stop(restore: true) } }
        .onReceive(model.$panelCloses.dropFirst()) { _ in if recording { stop(restore: true) } }
    }

    private func start() {
        message = nil
        recording = true
        model.hotKey.unregister()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stop(restore: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        if restore { model.restoreHotKey() }
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == 53 { stop(restore: true); return }   // Esc
        let code = UInt32(event.keyCode)
        let mods = HotKey.carbonModifiers(event.modifierFlags.intersection([.command, .option, .control, .shift]))
        guard AppModel.valid(code: Int(code), modifiers: Int(mods)) else {
            message = "Add Control, Option or Command."
            return
        }
        if let problem = AppModel.conflict(code: code, modifiers: mods) { message = problem; return }
        stop(restore: false)
        message = model.setHotKey(code: code, modifiers: mods) ? nil : "That shortcut is taken."
    }
}

/// A full-width row at the bottom of the panel, like a menu item: icon, title, hover highlight.
struct MenuRow: View {
    let symbol: String
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.vertical, 5).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.primary.opacity(0.1) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Settings card: the apps that can use the mic while muted.
struct AllowedAppsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsGroup(title: "Allowed while muted") {
            ForEach(model.allowedApps, id: \.self) { id in
                let app = InstalledApp(id: id)
                HStack(spacing: 8) {
                    Group {
                        if let icon = app.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app") }
                    }
                    .frame(width: 18, height: 18).frame(width: 22)
                    Text(app.name).font(.system(size: 13)).lineLimit(1)
                    Spacer()
                    Button { model.allowedApps.removeAll { $0 == id } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain).help("Remove")
                }
            }
            Menu {
                ForEach(InstalledApp.running(excluding: model.allowedApps)) { app in
                    Button(app.name) { model.allowedApps.append(app.id) }
                }
            } label: {
                Label("Add a running app", systemImage: "plus").font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).fixedSize()
            Text("For dictation apps. If a call or any other app is using the mic too, the mic stays muted for all of them.")
                .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct InstalledApp: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?

    init(id: String) {
        self.id = id
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            icon = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            name = id
            icon = nil
        }
    }

    /// Apps that are open now, without helpers that live inside another app.
    static func running(excluding: [String]) -> [InstalledApp] {
        let ids = NSWorkspace.shared.runningApplications.compactMap { app -> String? in
            guard app.activationPolicy != .prohibited, let id = app.bundleIdentifier, let path = app.bundleURL?.path,
                  path.hasSuffix(".app"), path.components(separatedBy: ".app/").count == 1,
                  !path.hasPrefix("/System/Library/"), id != Bundle.main.bundleIdentifier, !excluding.contains(id) else { return nil }
            return id
        }
        return Set(ids).map(InstalledApp.init(id:)).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
