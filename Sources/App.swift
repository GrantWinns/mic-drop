import QuartzCore
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// Settings and the objects the whole app shares.
final class AppModel: ObservableObject {
    let mic = MicController()
    let mixer = Mixer()
    let hotKey = HotKey()

    @Published private(set) var hotKeyLabel = ""
    /// Shown in the panel if macOS refused the shortcut at launch.
    @Published private(set) var hotKeyProblem: String?
    /// Goes up each time the panel closes. The shortcut recorder stops when it changes.
    @Published var panelCloses = 0
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var shakeReminder: Bool = UserDefaults.standard.object(forKey: "shakeReminder") as? Bool ?? true {
        didSet { UserDefaults.standard.set(shakeReminder, forKey: "shakeReminder") }
    }
    /// Apps that can use the mic while muted (bundle IDs, in the order the user added them).
    @Published var allowedApps: [String] = (UserDefaults.standard.stringArray(forKey: "allowedApps") ?? []) {
        didSet {
            UserDefaults.standard.set(allowedApps, forKey: "allowedApps")
            mic.allowedApps = Set(allowedApps)
        }
    }
    let cues = Cues()
    /// Which sound plays on mute and unmute. Picking one in Settings plays it once as a preview.
    @Published var soundStyle: SoundStyle = SoundStyle(rawValue: UserDefaults.standard.string(forKey: "soundStyle") ?? "") ?? .chime {
        didSet {
            UserDefaults.standard.set(soundStyle.rawValue, forKey: "soundStyle")
            if soundStyle != oldValue { cues.play(muted: false, style: soundStyle) }
        }
    }
    @Published var playSound: Bool = UserDefaults.standard.object(forKey: "playSound") as? Bool ?? true {
        didSet { UserDefaults.standard.set(playSound, forKey: "playSound") }
    }

    private let defaults = UserDefaults.standard
    private var keyCode: UInt32 = AppModel.defaultKey
    private var modifiers: UInt32 = AppModel.defaultModifiers

    static let defaultKey = UInt32(kVK_ANSI_D)
    static let defaultModifiers = UInt32(controlKey | shiftKey)
    private static let allowedModifiers = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    init() {
        mic.allowedApps = Set(allowedApps)

        // Stored values are checked before use. Bad values fall back to the default shortcut.
        if let code = defaults.object(forKey: "hotKeyCode") as? Int,
           let mods = defaults.object(forKey: "hotKeyModifiers") as? Int,
           AppModel.valid(code: code, modifiers: mods) {
            keyCode = UInt32(code)
            modifiers = UInt32(mods)
        }
        hotKeyLabel = HotKey.label(keyCode: keyCode, modifiers: modifiers)
        hotKey.onPress = { [weak self] in self?.mic.toggle() }
        if !hotKey.register(keyCode: keyCode, modifiers: modifiers) {
            hotKeyProblem = "The shortcut \(hotKeyLabel) does not work. Choose another one in Settings."
        }
    }

    static func valid(code: Int, modifiers: Int) -> Bool {
        guard (0...127).contains(code), modifiers >= 0, modifiers <= Int(UInt32.max) else { return false }
        let m = UInt32(modifiers)
        guard m & ~allowedModifiers == 0 else { return false }
        // Need Control, Option or Command, unless it is a function key. Shift alone would block typing.
        return m & UInt32(cmdKey | optionKey | controlKey) != 0 || isFunctionKey(UInt32(code))
    }

    /// Why a new shortcut is a bad choice, or nil if it is fine. The shortcut works in every app,
    /// so one modifier with a letter (Command-C, for example) would take that key away everywhere.
    static func conflict(code: UInt32, modifiers: UInt32) -> String? {
        if modifiers.nonzeroBitCount < 2, !isFunctionKey(code) { return "Use two modifier keys, for example ⌃⇧." }
        let shiftCommand = UInt32(cmdKey | shiftKey)
        if modifiers == shiftCommand, [6, 9, 17].contains(code) { return "Many apps use that shortcut." }   // Z, V, T
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let taken = keys.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                && ($0[kHISymbolicHotKeyCode as String] as? Int) == Int(code)
                && (($0[kHISymbolicHotKeyModifiers as String] as? Int) ?? 0) & Int(allowedModifiers) == Int(modifiers)
        }
        return taken ? "macOS uses that shortcut." : nil
    }

    static func isFunctionKey(_ code: UInt32) -> Bool {
        [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80].contains(code)
    }

    /// Changes the shortcut. Returns false, and keeps the old one, if macOS refuses the new one.
    func setHotKey(code: UInt32, modifiers mods: UInt32) -> Bool {
        guard AppModel.valid(code: Int(code), modifiers: Int(mods)), hotKey.register(keyCode: code, modifiers: mods) else {
            restoreHotKey()
            return false
        }
        keyCode = code
        modifiers = mods
        defaults.set(Int(code), forKey: "hotKeyCode")
        defaults.set(Int(mods), forKey: "hotKeyModifiers")
        hotKeyLabel = HotKey.label(keyCode: code, modifiers: mods)
        hotKeyProblem = nil
        return true
    }

    func restoreHotKey() { hotKey.register(keyCode: keyCode, modifiers: modifiers) }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Mic Drop: start at login failed: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var model: AppModel!
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var watch: Any?
    private var shakeWatch: Any?
    private var bypassWatch: Any?
    private var signals: [DispatchSourceSignal] = []

    static func main() {
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--watchdog", let parent = pid_t(args[2]), parent > 1 {
            Watchdog.run(parent: parent)
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MicController.unmuteStored()   // a mic left muted by a crash or power loss comes back on at launch
        model = AppModel()
        Watchdog.start()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        watch = model.mic.$muted.receive(on: DispatchQueue.main).sink { [weak self] in self?.draw(muted: $0) }
        draw(muted: model.mic.muted)
        bypassWatch = model.mic.$bypassing.dropFirst().removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            self.draw(muted: self.model.mic.muted)
        }
        shakeWatch = model.$shakeReminder.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] on in
            guard let self else { return }
            self.setReminder(on && self.model.mic.muted)
        }

        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: PanelView(model: model, mic: model.mic, mixer: model.mixer))

        // `kill` and Ctrl-C go through the normal quit, so the cleanup below always runs.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signals.append(src)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        model.mixer.resetAll()                       // every app back to its normal volume
        model.mic.setMuted(false)                    // the mic is always live again after quit
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let wantsPanel = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.option) == true
            || event?.modifierFlags.contains(.control) == true
        // A click on the icon while the panel is open (or just closed by this same click) only closes it.
        if popover.isShown { popover.performClose(nil); return }
        if Date().timeIntervalSince(closedAt) < 0.4 { return }
        if wantsPanel { togglePanel() } else { model.mic.toggle() }
    }

    private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = item.button {
            model.mixer.setVisible(true)
            NSApp.activate(ignoringOtherApps: true)
            // The panel hangs from an invisible window placed over the icon, not from the icon itself.
            // The icon changes width on mute, and a panel tied to it would slide sideways.
            if let host = button.window, let view = anchor.contentView {
                anchor.setFrame(host.convertToScreen(button.convert(button.bounds, to: nil)), display: false)
                anchor.orderFront(nil)
                popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            } else {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            }
            popover.contentViewController?.view.window?.makeKey()
            // Pull the panel up so it touches the menu bar.
            if let win = popover.contentViewController?.view.window, let bar = button.window {
                var f = win.frame
                let gap = bar.frame.minY - f.maxY
                if gap > 0 {
                    f.origin.y += gap + 3
                    win.setFrame(f, display: true)
                }
            }
        }
    }

    private var closedAt = Date.distantPast

    private lazy var anchor: NSWindow = {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.isReleasedWhenClosed = false
        w.contentView = NSView()
        return w
    }()

    func popoverDidClose(_ notification: Notification) {
        closedAt = Date()
        model.panelCloses += 1
        model.mixer.setVisible(false)
        anchor.orderOut(nil)
        model.restoreHotKey()   // in case the panel closed while a new shortcut was being recorded
    }

    private var reminder: Timer?

    /// While the mic is muted and another app is using it (a call), shake the red icon every few seconds.
    private func setReminder(_ on: Bool) {
        reminder?.invalidate()
        reminder = nil
        guard on else { return }
        reminder = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            guard let self, self.model.shakeReminder, self.model.mic.muted, self.model.mic.inUseByAnotherApp() else { return }
            self.shake()
        }
        reminder?.tolerance = 0.5
    }

    private func shake() {
        guard let button = item.button else { return }
        button.wantsLayer = true
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, -4, 4, -4, 4, -3, 3, -1, 0]
        a.duration = 0.55
        button.layer?.add(a, forKey: "shake")
    }

    private var lastMuted: Bool?
    private var quitting = false

    private func draw(muted: Bool) {
        guard let button = item.button else { return }
        if let last = lastMuted, last != muted, model.playSound, !quitting { model.cues.play(muted: muted, style: model.soundStyle) }
        lastMuted = muted
        setReminder(muted && model.shakeReminder)
        // Same size and shape as the orange macOS "mic in use" indicator: 36 x 24 on a 30-point menu bar.
        let bar = button.window?.frame.height ?? 24
        let height = max(18, min(24, bar - 6))
        if muted {
            button.imageScaling = .scaleNone
            let open = model.mic.bypassing
            button.image = AppDelegate.pill(height: height, open: open)
            button.toolTip = open ? "Muted, but an allowed app is listening" : "Mic is muted (\(model.hotKeyLabel))"
        } else {
            let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Mic is live")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Mic is live (\(model.hotKeyLabel))"
        }
    }

    /// Red with a slash: muted. Blue with a plain mic: muted, but an allowed app is listening right now.
    private static func pill(height: CGFloat, open: Bool) -> NSImage {
        // The canvas is 2 points taller than the pill, with the space on top. Centered in the menu bar,
        // that puts the pill 1 point lower, on the same line as the macOS indicator.
        let image = NSImage(size: NSSize(width: (height * 1.5).rounded(), height: height + 2), flipped: false) { canvas in
            let rect = NSRect(x: 0, y: 0, width: canvas.width, height: height)
            (open ? NSColor(srgbRed: 0.04, green: 0.48, blue: 1, alpha: 1) : NSColor(srgbRed: 1, green: 0.12, blue: 0.12, alpha: 1)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            let config = NSImage.SymbolConfiguration(pointSize: (height * 0.58).rounded(), weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: open ? "mic.fill" : "mic.slash.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let s = symbol.size
                symbol.draw(in: NSRect(x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width, height: s.height))
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = open ? "Muted, allowed app listening" : "Mic is muted"
        return image
    }
}

/// A second copy of this program that only waits for the main app to end.
/// If Mic Drop crashes or is force-quit while the mic is muted, the watchdog turns the mic back on.
/// After a normal quit there is nothing left to do, and it just exits.
enum Watchdog {
    static func start() {
        guard let main = Bundle.main.executableURL else { return }
        // The helper is the same program under a clear name, so Activity Monitor shows "Mic Drop Helper".
        let named = main.deletingLastPathComponent().appendingPathComponent("Mic Drop Helper")
        let exe = FileManager.default.isExecutableFile(atPath: named.path) ? named : main
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--watchdog", "\(getpid())"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    static func run(parent: pid_t) -> Never {
        let finish = {
            usleep(300_000)               // let a normal quit finish its own cleanup first
            MicController.unmuteStored()
            exit(0)
        }
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .main)
        source.setEventHandler(handler: finish)
        source.resume()
        if kill(parent, 0) != 0 { finish() }   // the app was already gone
        dispatchMain()
    }
}
