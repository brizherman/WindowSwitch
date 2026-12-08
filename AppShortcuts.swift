import AppKit
import Carbon

// MARK: Modelo

enum Side: Int, Codable { case none, left, right, any }

struct Hotkey: Codable, Equatable {
    var key: Int64
    var name: String
    var cmd: Side
    var opt: Side
    var ctrl: Bool
    var shift: Bool

    static func side(_ raw: UInt64, _ on: Bool, left: UInt64, right: UInt64) -> Side {
        guard on else { return .none }
        let l = raw & left != 0, r = raw & right != 0
        return l && !r ? .left : (r && !l ? .right : .any)
    }
    // Teclas con nombre propio; el resto usa el carácter de la tecla.
    static let specialNames: [Int64: String] = [36: "Return", 76: "Enter", 48: "Tab", 49: "Space", 51: "Delete", 117: "Forward Delete", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]

    init(key: Int64, name: String, cmd: Side, opt: Side, ctrl: Bool, shift: Bool) {
        self.key = key; self.name = name; self.cmd = cmd; self.opt = opt; self.ctrl = ctrl; self.shift = shift
    }
    init?(event: NSEvent) {
        let raw = UInt64(event.modifierFlags.rawValue), f = event.modifierFlags
        let key = Int64(event.keyCode)
        let name = Hotkey.specialNames[key] ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        guard !name.isEmpty else { return nil }
        self.init(key: key, name: name,
                  cmd: Hotkey.side(raw, f.contains(.command), left: 0x08, right: 0x10),
                  opt: Hotkey.side(raw, f.contains(.option), left: 0x20, right: 0x40),
                  ctrl: f.contains(.control), shift: f.contains(.shift))
        guard cmd != .none || opt != .none || ctrl else { return nil }
    }
    func matches(_ k: Int64, _ f: CGEventFlags) -> Bool {
        guard k == key, f.contains(.maskControl) == ctrl, f.contains(.maskShift) == shift else { return false }
        func ok(_ s: Side, _ on: Bool, _ l: UInt64, _ r: UInt64) -> Bool {
            switch s { case .none: return !on; case .any: return on; case .left: return f.rawValue & l != 0; case .right: return f.rawValue & r != 0 }
        }
        return ok(cmd, f.contains(.maskCommand), 0x08, 0x10) && ok(opt, f.contains(.maskAlternate), 0x20, 0x40)
    }
    func overlaps(_ o: Hotkey) -> Bool {
        func s(_ a: Side, _ b: Side) -> Bool { a == b || (a != .none && b != .none && (a == .any || b == .any)) }
        return key == o.key && ctrl == o.ctrl && shift == o.shift && s(cmd, o.cmd) && s(opt, o.opt)
    }
    var display: String {
        let sides = [cmd, opt].filter { $0 != .none }
        let prefix = !sides.isEmpty && sides.allSatisfy({ $0 == .right }) ? "Right " : (!sides.isEmpty && sides.allSatisfy({ $0 == .left }) ? "Left " : "")
        func mark(_ s: Side, _ glyph: String) -> String {
            if s == .none { return "" }
            if prefix.isEmpty && s == .right { return "R" + glyph }
            if prefix.isEmpty && s == .left { return "L" + glyph }
            return glyph
        }
        return prefix + (ctrl ? "⌃" : "") + (shift ? "⇧" : "") + mark(cmd, "⌘") + mark(opt, "⌥") + " " + name
    }
    // Modificadores en el formato de Carbon y de las preferencias de macOS (sin distinguir lado).
    var carbonModifiers: UInt32 { (cmd != .none ? UInt32(cmdKey) : 0) | (opt != .none ? UInt32(optionKey) : 0) | (ctrl ? UInt32(controlKey) : 0) | (shift ? UInt32(shiftKey) : 0) }
    var systemModifiers: Int { (shift ? 0x20000 : 0) | (ctrl ? 0x40000 : 0) | (opt != .none ? 0x80000 : 0) | (cmd != .none ? 0x100000 : 0) }
}

struct AppShortcut: Codable {
    var bundleID: String
    var path: String
    var hotkey: Hotkey?
    var newWindow: Bool
    var url: URL { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) ?? URL(fileURLWithPath: path) }
    var name: String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
}

// Mientras se graba un atajo en la tabla, WindowSwitch deja pasar todas las teclas.
var shortcutRecording = false

final class AppShortcutStore {
    static let shared = AppShortcutStore()
    var items: [AppShortcut] { didSet { save() } }
    init() {
        if let data = UserDefaults.standard.data(forKey: "appShortcuts"), let saved = try? JSONDecoder().decode([AppShortcut].self, from: data) {
            items = saved
        } else {
            func right(_ key: Int64, _ name: String) -> Hotkey { Hotkey(key: key, name: name, cmd: .right, opt: .right, ctrl: false, shift: false) }
            let defaults: [(String, String, Hotkey, Bool)] = [
                ("com.mitchellh.ghostty", "/Applications/Ghostty.app", right(36, "Return"), true),
                ("com.google.Chrome", "/Applications/Google Chrome.app", right(11, "B"), false),
                ("com.microsoft.VSCode", "/Applications/Visual Studio Code.app", right(45, "N"), false),
                ("md.obsidian", "/Applications/Obsidian.app", right(31, "O"), false),
                ("com.apple.finder", "/System/Library/CoreServices/Finder.app", right(3, "F"), false)]
            items = defaults.map { AppShortcut(bundleID: $0.0, path: $0.1, hotkey: $0.2, newWindow: $0.3) }
            save()
        }
    }
    func save() { if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: "appShortcuts") } }
    func match(_ key: Int64, _ flags: CGEventFlags) -> AppShortcut? { items.first { $0.hotkey?.matches(key, flags) == true } }
}

// MARK: Abrir apps

enum AppLauncher {
    // Bring to Front: abre la app o la trae al frente (si no tiene ventanas, macOS le pide una).
    // New Window: si ya tiene ventanas, además presiona ⌘N.
    static func launch(_ shortcut: AppShortcut) {
        DispatchQueue.global(qos: .userInitiated).async {
            var hasWindows = false
            if shortcut.newWindow, let app = NSRunningApplication.runningApplications(withBundleIdentifier: shortcut.bundleID).first {
                let ax = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(ax, 0.3)
                hasWindows = !((attribute(ax, kAXWindowsAttribute) as? [AXUIElement]) ?? []).isEmpty
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: shortcut.url, configuration: config) { app, _ in
                guard hasWindows, let app = app else { return }
                for _ in 0..<20 {
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                    usleep(25_000)
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
                let source = CGEventSource(stateID: .privateState)
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: source, virtualKey: 45, keyDown: down)
                    e?.flags = .maskCommand; e?.post(tap: .cghidEventTap)
                }
            }
        }
    }
}

// MARK: Atajos ocupados

enum ConflictChecker {
    static let systemNames: [Int: String] = [7: "Move focus to the menu bar", 8: "Move focus to the Dock", 9: "Move focus to active window", 10: "Move focus to window toolbar",
        11: "Move focus to floating window", 12: "Turn keyboard access on or off", 13: "Change the way Tab moves focus", 27: "Move focus to next window",
        28: "Save picture of screen as a file", 29: "Copy picture of screen", 30: "Save picture of selected area", 31: "Copy picture of selected area",
        32: "Mission Control", 33: "Application windows", 36: "Show Desktop", 52: "Turn Dock hiding on/off", 60: "Select previous input source",
        61: "Select next input source", 64: "Show Spotlight search", 65: "Show Finder search window", 79: "Move left a Space", 81: "Move right a Space",
        184: "Screenshot and recording options"]

    static func builtIns() -> [(Hotkey, String)] {
        var list: [(Hotkey, String)] = [
            (Hotkey(key: 48, name: "Tab", cmd: .any, opt: .none, ctrl: false, shift: false), "WindowSwitch: window switcher"),
            (Hotkey(key: 48, name: "Tab", cmd: .any, opt: .none, ctrl: false, shift: true), "WindowSwitch: window switcher (reverse)")]
        if UserDefaults.standard.object(forKey: "moveToDesktop") as? Bool ?? true {
            for (i, key) in digitKeys.enumerated() {
                list.append((Hotkey(key: key, name: "\(i + 1)", cmd: .right, opt: .right, ctrl: false, shift: false), "WindowSwitch: move window to Desktop \(i + 1)"))
            }
        }
        return list
    }

    // Revisa la tabla, WindowSwitch, macOS, atajos globales de otras apps y menús de las apps abiertas.
    static func check(_ h: Hotkey, skipping index: Int, completion: @escaping ([String]) -> Void) {
        var found: [String] = []
        for (i, item) in AppShortcutStore.shared.items.enumerated() where i != index {
            if let other = item.hotkey, other.overlaps(h) { found.append("WindowSwitch: opens \(item.name)") }
        }
        for (other, label) in builtIns() where other.overlaps(h) { found.append(label) }
        let system = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        for (id, value) in system {
            guard let item = value as? [String: Any], (item["enabled"] as? NSNumber)?.boolValue == true,
                  let params = (item["value"] as? [String: Any])?["parameters"] as? [Int], params.count == 3,
                  params[1] == Int(h.key), params[2] & 0x1E0000 == h.systemModifiers, let n = Int(id) else { continue }
            let name = (118...133).contains(n) ? "Switch to Desktop \(n - 117)" : (systemNames[n] ?? "system shortcut #\(n)")
            found.append("macOS: \(name)")
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(h.key), h.carbonModifiers, EventHotKeyID(signature: 0x57535754, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if status == OSStatus(eventHotKeyExistsErr) { found.append("Another app has it as a global shortcut") }
        if let ref = ref { UnregisterEventHotKey(ref) }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid() }
        DispatchQueue.global(qos: .userInitiated).async {
            var menus: [String] = []
            for app in apps {
                let ax = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(ax, 0.3)
                guard let bar = element(attribute(ax, kAXMenuBarAttribute)) else { continue }
                var budget = 4000
                for title in menuMatches(bar, h, depth: 6, budget: &budget) { menus.append("\(app.localizedName ?? "App"): \(title)") }
            }
            DispatchQueue.main.async { completion(found + Array(Set(menus)).sorted()) }
        }
    }

    static func menuMatches(_ node: AXUIElement, _ h: Hotkey, depth: Int, budget: inout Int) -> [String] {
        guard depth > 0, budget > 0, let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        var result: [String] = []
        for child in children {
            budget -= 1
            if budget <= 0 { break }
            let char = attribute(child, kAXMenuItemCmdCharAttribute) as? String
            let virtualKey = (attribute(child, kAXMenuItemCmdVirtualKeyAttribute) as? NSNumber)?.intValue
            if char != nil || virtualKey != nil {
                let mods = (attribute(child, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue ?? 0
                let sameMods = (mods & 8 == 0) == (h.cmd != .none) && (mods & 1 != 0) == h.shift && (mods & 2 != 0) == (h.opt != .none) && (mods & 4 != 0) == h.ctrl
                let sameKey = virtualKey.map { Int64($0) == h.key } ?? (char?.uppercased() == h.name.uppercased())
                if sameMods && sameKey, let title = attribute(child, kAXTitleAttribute) as? String, !title.isEmpty { result.append(title) }
            }
            result += menuMatches(child, h, depth: depth - 1, budget: &budget)
        }
        return result
    }
}

// MARK: Botón que graba atajos

final class RecorderButton: NSButton {
    var hotkey: Hotkey? { didSet { refresh() } }
    var onRecord: ((Hotkey?) -> Void)?
    private var recording = false { didSet { shortcutRecording = recording; refresh() } }
    override var acceptsFirstResponder: Bool { true }
    func refresh() { title = recording ? "Type shortcut…" : (hotkey?.display ?? "Record Shortcut") }
    override func mouseDown(with event: NSEvent) { recording = true; window?.makeFirstResponder(self) }
    override func resignFirstResponder() -> Bool { recording = false; return super.resignFirstResponder() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        handle(event); return true
    }
    override func keyDown(with event: NSEvent) { if recording { handle(event) } else { super.keyDown(with: event) } }
    private func handle(_ event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain && event.keyCode == 53 { recording = false; return }
        if plain && (event.keyCode == 51 || event.keyCode == 117) { recording = false; onRecord?(nil); return }
        guard let h = Hotkey(event: event) else { NSSound.beep(); return }
        recording = false
        onRecord?(h)
    }
}

// MARK: Ventana App Shortcuts

final class ShortcutsWindow: NSObject {
    static let shared = ShortcutsWindow()
    var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "WindowSwitch Shortcuts"
            w.isReleasedWhenClosed = false
            window = w
        }
        rebuild()
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func label(_ text: String, bold: Bool = false, size: CGFloat = 13, color: NSColor = .labelColor, width: CGFloat? = nil) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = bold ? .boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        if let width = width { l.widthAnchor.constraint(equalToConstant: width).isActive = true }
        return l
    }
    func row(_ views: [NSView]) -> NSStackView {
        let r = NSStackView(views: views); r.orientation = .horizontal; r.spacing = 12; r.alignment = .centerY; return r
    }

    func rebuild() {
        guard let window = window else { return }
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)

        stack.addArrangedSubview(label("App Shortcuts", bold: true, size: 15))
        stack.addArrangedSubview(row([label("App", color: .secondaryLabelColor, width: 200), label("Shortcut", color: .secondaryLabelColor, width: 170), label("If Already Open", color: .secondaryLabelColor, width: 170)]))
        for (index, item) in AppShortcutStore.shared.items.enumerated() {
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: item.url.path))
            icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
            let name = label(item.name, width: 172)
            let recorder = RecorderButton(title: "", target: nil, action: nil)
            recorder.bezelStyle = .rounded
            recorder.hotkey = item.hotkey
            recorder.widthAnchor.constraint(equalToConstant: 170).isActive = true
            recorder.onRecord = { [weak self] h in self?.assign(h, to: index) }
            let mode = NSPopUpButton(frame: .zero, pullsDown: false)
            mode.addItems(withTitles: ["Bring to Front", "New Window (⌘N)"])
            mode.selectItem(at: item.newWindow ? 1 : 0)
            mode.tag = index; mode.target = self; mode.action = #selector(changeMode(_:))
            mode.widthAnchor.constraint(equalToConstant: 170).isActive = true
            let remove = NSButton(title: "Remove", target: self, action: #selector(remove(_:)))
            remove.tag = index
            stack.addArrangedSubview(row([icon, name, recorder, mode, remove]))
        }
        stack.addArrangedSubview(NSButton(title: "Add App…", target: self, action: #selector(add)))
        stack.addArrangedSubview(label("Click a shortcut and press the new keys. Esc cancels, Delete clears.", size: 11, color: .secondaryLabelColor))

        let line = NSBox(); line.boxType = .separator
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        stack.addArrangedSubview(label("Window Shortcuts", bold: true, size: 15))
        let moveOn = UserDefaults.standard.object(forKey: "moveToDesktop") as? Bool ?? true
        let fixed: [(String, String)] = [
            ("⌘ Tab", "Switch windows (⇧ goes back, Esc cancels)"),
            ("Right ⌘⌥ 1–5", "Move window to Desktop 1–5, creating it if missing" + (moveOn ? "" : " (off)")),
            ("⌃ 1–5", "Go to Desktop 1–5 (macOS)")]
        for (keys, text) in fixed {
            let k = label(keys, width: 200); k.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
            stack.addArrangedSubview(row([k, label(text)]))
        }
        stack.addArrangedSubview(label("Turn moving windows on or off in the ⇥ menu bar menu.", size: 11, color: .secondaryLabelColor))

        window.contentView = stack
        window.setContentSize(stack.fittingSize)
    }

    func assign(_ h: Hotkey?, to index: Int) {
        guard AppShortcutStore.shared.items.indices.contains(index) else { return }
        guard let h = h else { AppShortcutStore.shared.items[index].hotkey = nil; rebuild(); return }
        ConflictChecker.check(h, skipping: index) { [weak self] conflicts in
            guard AppShortcutStore.shared.items.indices.contains(index) else { return }
            if !conflicts.isEmpty {
                let alert = NSAlert()
                alert.messageText = "\(h.display) is already in use"
                alert.informativeText = conflicts.map { "• " + $0 }.joined(separator: "\n") + "\n\nIf you use it anyway, this shortcut will open \(AppShortcutStore.shared.items[index].name) instead."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Use Anyway")
                guard alert.runModal() == .alertSecondButtonReturn else { self?.rebuild(); return }
            }
            AppShortcutStore.shared.items[index].hotkey = h
            self?.rebuild()
        }
    }
    @objc func changeMode(_ sender: NSPopUpButton) {
        guard AppShortcutStore.shared.items.indices.contains(sender.tag) else { return }
        AppShortcutStore.shared.items[sender.tag].newWindow = sender.indexOfSelectedItem == 1
    }
    @objc func remove(_ sender: NSButton) {
        guard AppShortcutStore.shared.items.indices.contains(sender.tag) else { return }
        AppShortcutStore.shared.items.remove(at: sender.tag)
        rebuild()
    }
    @objc func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return }
        AppShortcutStore.shared.items.append(AppShortcut(bundleID: id, path: url.path, hotkey: nil, newWindow: false))
        rebuild()
    }
}
