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
    init?(keyCode: UInt16, flags f: NSEvent.ModifierFlags, characters: String?) {
        let raw = UInt64(f.rawValue)
        let key = Int64(keyCode)
        let name = Hotkey.specialNames[key] ?? (characters ?? "").uppercased()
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
    // Siguen presionados los modificadores del atajo (para saber cuándo se suelta el de cambiar ventanas).
    func held(_ f: CGEventFlags) -> Bool {
        func ok(_ s: Side, _ on: Bool, _ l: UInt64, _ r: UInt64) -> Bool {
            switch s { case .none: return true; case .any: return on; case .left: return f.rawValue & l != 0; case .right: return f.rawValue & r != 0 }
        }
        return ok(cmd, f.contains(.maskCommand), 0x08, 0x10) && ok(opt, f.contains(.maskAlternate), 0x20, 0x40) && (!ctrl || f.contains(.maskControl))
    }
    var cgFlags: CGEventFlags {
        var f: CGEventFlags = []
        if cmd != .none { f.insert(.maskCommand) }
        if opt != .none { f.insert(.maskAlternate) }
        if ctrl { f.insert(.maskControl) }
        if shift { f.insert(.maskShift) }
        return f
    }
    func overlaps(_ o: Hotkey) -> Bool {
        func s(_ a: Side, _ b: Side) -> Bool { a == b || (a != .none && b != .none && (a == .any || b == .any)) }
        return key == o.key && ctrl == o.ctrl && shift == o.shift && s(cmd, o.cmd) && s(opt, o.opt)
    }
    // Ejemplo: "Right ⌘ + ⌥ + B", "⌃ + 1–5". Si los lados se mezclan: "R⌘ + L⌥ + B".
    var modifierText: String {
        let sides = [cmd, opt].filter { $0 != .none }
        let prefix = !sides.isEmpty && sides.allSatisfy({ $0 == .right }) ? "Right " : (!sides.isEmpty && sides.allSatisfy({ $0 == .left }) ? "Left " : "")
        func mark(_ s: Side, _ glyph: String) -> String? {
            switch s {
            case .none: return nil
            case .right: return prefix.isEmpty ? "R" + glyph : glyph
            case .left: return prefix.isEmpty ? "L" + glyph : glyph
            case .any: return glyph
            }
        }
        let parts = [ctrl ? "⌃" : nil, shift ? "⇧" : nil, mark(cmd, "⌘"), mark(opt, "⌥")].compactMap { $0 }
        return prefix + parts.joined(separator: " + ")
    }
    var display: String { modifierText.isEmpty ? name : modifierText + " + " + name }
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

// Atajos de ventanas: solo cambian los modificadores; la tecla es Tab o los números 1–5.
enum WindowShortcuts {
    static let defaultSwitcher = Hotkey(key: 48, name: "Tab", cmd: .any, opt: .none, ctrl: false, shift: false)
    static let defaultMove = Hotkey(key: 18, name: "1–5", cmd: .right, opt: .right, ctrl: false, shift: false)
    static let defaultDesktop = Hotkey(key: 18, name: "1–5", cmd: .none, opt: .any, ctrl: false, shift: false)
    static func load(_ key: String) -> Hotkey? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Hotkey.self, from: $0) } }
    static func save(_ h: Hotkey, _ key: String) { if let d = try? JSONEncoder().encode(h) { UserDefaults.standard.set(d, forKey: key) } }
    static var switcher = load("switcherHotkey") ?? defaultSwitcher { didSet { save(switcher, "switcherHotkey") } }
    static var move = load("moveHotkey") ?? defaultMove { didSet { save(move, "moveHotkey") } }
    static let defaultRetile = Hotkey(key: 17, name: "T", cmd: .right, opt: .right, ctrl: false, shift: false)
    static var retile = load("retileHotkey") ?? defaultRetile { didSet { save(retile, "retileHotkey") } }
    static let defaultArrange = Hotkey(key: 2, name: "D", cmd: .right, opt: .right, ctrl: false, shift: false)
    static var arrange = load("arrangeHotkey") ?? defaultArrange { didSet { save(arrange, "arrangeHotkey") } }
    // Atajos con cualquier tecla (no Tab ni 1–5).
    static let anyKeyKinds: Set<String> = ["retile", "arrange"]
    // macOS no distingue lados en sus atajos, así que Go to Desktop no los guarda.
    static var desktop = load("desktopHotkey") ?? defaultDesktop { didSet { save(desktop, "desktopHotkey"); applyDesktop() } }
    static func applyDesktop() {
        let mods = desktop.systemModifiers
        DispatchQueue.global(qos: .userInitiated).async { setupDesktopShortcuts(mods) }
    }
    static func digits(_ h: Hotkey) -> [Hotkey] { digitKeys.enumerated().map { var d = h; d.key = $0.element; d.name = "\($0.offset + 1)"; return d } }
}

final class AppShortcutStore {
    static let shared = AppShortcutStore()
    var items: [AppShortcut] { didSet { save() } }
    init() {
        if let data = UserDefaults.standard.data(forKey: "appShortcuts"), let saved = try? JSONDecoder().decode([AppShortcut].self, from: data) {
            items = saved
        } else {
            func right(_ key: Int64, _ name: String) -> Hotkey { Hotkey(key: key, name: name, cmd: .right, opt: .right, ctrl: false, shift: false) }
            let defaults: [(String, String, Hotkey, Bool)] = [
                ("com.mitchellh.ghostty", "/Applications/Ghostty.app", Hotkey(key: 36, name: "Return", cmd: .left, opt: .none, ctrl: false, shift: false), true),
                ("com.google.Chrome", "/Applications/Google Chrome.app", right(11, "B"), true),
                ("com.microsoft.VSCode", "/Applications/Visual Studio Code.app", right(45, "N"), true),
                ("md.obsidian", "/Applications/Obsidian.app", right(31, "O"), true),
                ("com.apple.finder", "/System/Library/CoreServices/Finder.app", right(3, "F"), true)]
            items = defaults.map { AppShortcut(bundleID: $0.0, path: $0.1, hotkey: $0.2, newWindow: $0.3) }
            save()
        }
    }
    func save() { if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: "appShortcuts") } }
    func match(_ key: Int64, _ flags: CGEventFlags) -> AppShortcut? { items.first { $0.hotkey?.matches(key, flags) == true } }
}

// MARK: Escritorios al arrancar

// Una app por escritorio (1–5). command solo se usa con Ghostty: lo ejecuta al abrir (-e).
struct DesktopApp: Codable {
    var bundleID: String
    var path: String
    var command: String
    var url: URL { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) ?? URL(fileURLWithPath: path) }
    var name: String { FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "") }
    var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil || FileManager.default.fileExists(atPath: path) }
    var acceptsCommand: Bool { bundleID == "com.mitchellh.ghostty" }
}

final class DesktopStore {
    static let shared = DesktopStore()
    static let maxDesktops = 5
    static let defaults = [
        DesktopApp(bundleID: "com.mitchellh.ghostty", path: "/Applications/Ghostty.app", command: "herdr"),
        DesktopApp(bundleID: "net.whatsapp.WhatsApp", path: "/Applications/WhatsApp.app", command: ""),
        DesktopApp(bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app", command: ""),
        DesktopApp(bundleID: "com.microsoft.Outlook", path: "/Applications/Microsoft Outlook.app", command: "")]
    var items: [DesktopApp] { didSet { save() } }
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "setupDesktops") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "setupDesktops") }
    }
    // Escritorio para las apps que no están en la lista (0 = no moverlas).
    var othersDesktop: Int {
        get { UserDefaults.standard.object(forKey: "otherAppsDesktop") as? Int ?? 5 }
        set { UserDefaults.standard.set(newValue, forKey: "otherAppsDesktop") }
    }
    var arrangeAtLaunch: Bool {
        get { UserDefaults.standard.object(forKey: "arrangeAtLaunch") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "arrangeAtLaunch") }
    }
    // Apaga "Automatically rearrange Spaces based on most recent use" para que el escritorio 2 siga siendo el 2.
    var keepOrder: Bool {
        get { UserDefaults.standard.object(forKey: "keepDesktopOrder") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepDesktopOrder") }
    }
    init() {
        if let data = UserDefaults.standard.data(forKey: "desktopApps"), let saved = try? JSONDecoder().decode([DesktopApp].self, from: data) {
            items = saved
        } else {
            items = DesktopStore.defaults
            save()
        }
    }
    func save() { if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: "desktopApps") } }
}

// MARK: Abrir apps

enum AppLauncher {
    // Bring to Front: abre la app o la trae al frente (si no tiene ventanas, macOS le pide una).
    // New Window: si ya tiene ventanas, además presiona ⌘N.
    // Bring to Front con la app solo en otro escritorio: trae su ventana al escritorio actual
    // (salta un instante a ese escritorio, la agarra y vuelve con ella, igual que Move Window to Desktop).
    static func launch(_ shortcut: AppShortcut) {
        let desktopFlags = WindowShortcuts.desktop.cgFlags
        DispatchQueue.global(qos: .userInitiated).async {
            var origin: Int?
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: shortcut.bundleID).first {
                // New Window con la app abierta: pulsa su comando ⌘N del menú sin activarla, así la ventana nace aquí
                // y macOS no te lleva al escritorio donde están sus otras ventanas.
                if shortcut.newWindow {
                    switch newWindowFromMenu(app) {
                    case .created: return
                    case .ignored: newWindowElsewhere(app, flags: desktopFlags); return
                    case .noMenu: break
                    }
                }
                if !shortcut.newWindow { origin = SpaceJumper.jump(to: SpaceJumper.windows(of: app.processIdentifier), flags: desktopFlags) }
            }
            if let origin = origin, let app = NSRunningApplication.runningApplications(withBundleIdentifier: shortcut.bundleID).first {
                bringBack(app, to: origin, flags: desktopFlags)
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: shortcut.url, configuration: config) { _, _ in }
        }
    }
    enum MenuResult { case created, ignored, noMenu }
    // Comando de menú que abre una ventana: por nombre en apps donde ⌘N no lo hace, si no el de ⌘N.
    static func newWindowItem(_ app: NSRunningApplication) -> AXUIElement? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        guard let bar = element(attribute(ax, kAXMenuBarAttribute)) else { return nil }
        let byTitle: [String: String] = ["md.obsidian": "New Window"]
        return byTitle[app.bundleIdentifier ?? ""].flatMap { findTitled(bar, $0, depth: 4) } ?? findCommandN(bar, depth: 4)
    }
    // Pulsa el comando y espera la ventana nueva. Devuelve false si no apareció ninguna.
    static func pressAndWait(_ item: AXUIElement, _ app: NSRunningApplication, tries: Int) -> Bool {
        let before = Set(SpaceJumper.windows(of: app.processIdentifier).map { $0.id })
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { return false }
        for _ in 0..<tries {
            if SpaceJumper.windows(of: app.processIdentifier).contains(where: { $0.onscreen && !before.contains($0.id) }) { return true }
            usleep(30_000)
        }
        return false
    }
    static func activate(_ app: NSRunningApplication) {
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
            DispatchQueue.main.sync { _ = app.activate(options: []) }
            usleep(50_000)
        }
    }
    // Pulsa el comando sin activar la app, así la ventana nace aquí y macOS no te lleva a otro escritorio.
    // Si la app lo ignora (Obsidian lo hace estando en segundo plano), no la activa: devuelve .ignored.
    static func newWindowFromMenu(_ app: NSRunningApplication) -> MenuResult {
        guard let item = newWindowItem(app) else { return .noMenu }
        guard pressAndWait(item, app, tries: 17) else { return .ignored }
        activate(app)
        return .created
    }
    // Plan B: ir al escritorio de la app, pulsar el comando ahí (al frente sí funciona) y volver con la ventana nueva.
    static func newWindowElsewhere(_ app: NSRunningApplication, flags: CGEventFlags) {
        func fail(_ origin: Int?) {
            if let origin = origin, SpaceJumper.currentDesktop() != origin { SpaceJumper.go(to: origin, flags: flags); usleep(450_000) }
            DispatchQueue.main.async { NSSound.beep() }
        }
        guard let origin = SpaceJumper.jump(to: SpaceJumper.windows(of: app.processIdentifier), flags: flags) else { fail(nil); return }
        activate(app)
        usleep(300_000)
        guard let item = newWindowItem(app), pressAndWait(item, app, tries: 50) else { fail(origin); return }
        usleep(250_000)
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        if let window = element(attribute(ax, kAXFocusedWindowAttribute)) { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
        if !delegate.performMove(app: app, desktop: origin) { fail(origin); return }
        usleep(400_000)
        if SpaceJumper.currentDesktop() != origin { SpaceJumper.go(to: origin, flags: flags); usleep(450_000) }
        activate(app)
    }
    static func findTitled(_ node: AXUIElement, _ title: String, depth: Int) -> AXUIElement? {
        guard depth > 0, let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for child in children {
            if attribute(child, kAXTitleAttribute) as? String == title, (attribute(child, kAXEnabledAttribute) as? Bool) != false { return child }
            if let found = findTitled(child, title, depth: depth - 1) { return found }
        }
        return nil
    }
    static func findCommandN(_ node: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth > 0, let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for child in children {
            if (attribute(child, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "N",
               ((attribute(child, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue ?? 0) == 0,
               (attribute(child, kAXEnabledAttribute) as? Bool) != false { return child }
            if let found = findCommandN(child, depth: depth - 1) { return found }
        }
        return nil
    }
    // Ya en el escritorio de la app: la activa, espera a que macOS termine, agarra su ventana y vuelve con ella.
    // Al final comprueba que quedaste en el escritorio de origen; si no, vuelve ahí y trae la app al frente.
    static func bringBack(_ app: NSRunningApplication, to origin: Int, flags: CGEventFlags) {
        func activate() {
            for _ in 0..<20 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                DispatchQueue.main.sync { _ = app.activate(options: []) }
                usleep(50_000)
            }
        }
        activate()
        usleep(300_000)
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        if let window = (attribute(ax, kAXWindowsAttribute) as? [AXUIElement])?.first {
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(ax, kAXFocusedWindowAttribute as CFString, window)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            usleep(150_000)
            if !delegate.performMove(app: app, desktop: origin) { DispatchQueue.main.async { NSSound.beep() } }
        }
        usleep(400_000)
        if SpaceJumper.currentDesktop() != origin {
            SpaceJumper.go(to: origin, flags: flags)
            usleep(450_000)
        }
        activate()
    }
}

// MARK: Escritorios de las ventanas

enum SpaceJumper {
    struct AppWindow { let id: Int; let onscreen: Bool; let space: Int? }
    // Ventanas normales de la app (no paneles ni barras finas), de adelante hacia atrás, con su escritorio.
    static func windows(of pid: pid_t) -> [AppWindow] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? Int) == Int(pid), (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? Int, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let b = w[kCGWindowBounds as String] as? [String: Any], (b["Width"] as? Double ?? 0) >= 100, (b["Height"] as? Double ?? 0) >= 100 else { return nil }
            let spaces = CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [id] as CFArray) as? [Int] ?? []
            return AppWindow(id: id, onscreen: (w[kCGWindowIsOnscreen as String] as? Bool) ?? false, space: spaces.first)
        }
    }
    // Si la app no tiene ventanas visibles aquí pero sí en otro escritorio (1–5), salta ahí.
    // Devuelve el número del escritorio de origen (1–5) para volver con la ventana, o nil si no saltó.
    static func jump(to windows: [AppWindow], flags: CGEventFlags) -> Int? {
        if windows.contains(where: { $0.onscreen }) { return nil }
        guard let displays = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]] else { return nil }
        var index: [Int: Int] = [:], current: Set<Int> = []
        for display in displays {
            let normal = (display["Spaces"] as? [[String: Any]] ?? []).filter { ($0["type"] as? Int) == 0 }.compactMap { $0["ManagedSpaceID"] as? Int }
            for (i, id) in normal.enumerated() { index[id] = i }
            if let c = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int { current.insert(c) }
        }
        guard let target = windows.lazy.compactMap({ $0.space }).first(where: { !current.contains($0) && (index[$0] ?? 99) < digitKeys.count }),
              let i = index[target], let from = current.compactMap({ index[$0] }).first(where: { $0 < digitKeys.count }) else { return nil }
        go(to: i + 1, flags: flags)
        usleep(450_000)
        return from + 1
    }
    // Presiona el atajo Go to Desktop N.
    static func go(to desktop: Int, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(digitKeys[desktop - 1]), keyDown: down)
            e?.flags = flags; e?.post(tap: .cghidEventTap)
        }
    }
    // Número del escritorio actual (1, 2…) de la pantalla principal.
    static func currentDesktop() -> Int? {
        guard let display = (CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]])?.first else { return nil }
        let normal = (display["Spaces"] as? [[String: Any]] ?? []).filter { ($0["type"] as? Int) == 0 }.compactMap { $0["ManagedSpaceID"] as? Int }
        let current = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
        return normal.firstIndex { $0 == current }.map { $0 + 1 }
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

    // Atajos propios de WindowSwitch según la configuración actual, menos el que se está editando.
    static func builtIns(skip: String) -> [(Hotkey, String)] {
        var list: [(Hotkey, String)] = []
        if skip != "switcher" {
            var reverse = WindowShortcuts.switcher; reverse.shift = true
            list += [(WindowShortcuts.switcher, "WindowSwitch: Switch Windows"), (reverse, "WindowSwitch: Switch Windows (back)")]
        }
        if skip != "retile" { list.append((WindowShortcuts.retile, "WindowSwitch: Retile Now")) }
        if skip != "arrange" { list.append((WindowShortcuts.arrange, "WindowSwitch: Arrange Desktops")) }
        if skip != "move", UserDefaults.standard.object(forKey: "moveToDesktop") as? Bool ?? true {
            list += WindowShortcuts.digits(WindowShortcuts.move).map { ($0, "WindowSwitch: Move Window to Desktop \($0.name)") }
        }
        return list
    }

    // Revisa la tabla, WindowSwitch, macOS, atajos globales de otras apps y menús de las apps abiertas.
    // skip: "row:N", "switcher", "move" o "desktop" (el atajo que se está editando).
    static func check(_ keys: [Hotkey], skip: String, completion: @escaping ([String]) -> Void) {
        var found: [String] = []
        for (i, item) in AppShortcutStore.shared.items.enumerated() where skip != "row:\(i)" {
            if let other = item.hotkey, keys.contains(where: { other.overlaps($0) }) { found.append("WindowSwitch: opens \(item.name)") }
        }
        for (other, label) in builtIns(skip: skip) where keys.contains(where: { other.overlaps($0) }) { found.append(label) }
        let system = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        for (id, value) in system {
            guard let n = Int(id), !(skip == "desktop" && (118...133).contains(n)), let item = value as? [String: Any], (item["enabled"] as? NSNumber)?.boolValue == true,
                  let params = (item["value"] as? [String: Any])?["parameters"] as? [Int], params.count == 3,
                  keys.contains(where: { params[1] == Int($0.key) && params[2] & 0x1E0000 == $0.systemModifiers }) else { continue }
            let name = (118...133).contains(n) ? "Switch to Desktop \(n - 117)" : (systemNames[n] ?? "system shortcut #\(n)")
            found.append("macOS: \(name)")
        }
        for h in keys {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(h.key), h.carbonModifiers, EventHotKeyID(signature: 0x57535754, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
            if let ref = ref { UnregisterEventHotKey(ref) }
            if status == OSStatus(eventHotKeyExistsErr) { found.append("Another app uses \(h.display) as a global shortcut") }
        }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != getpid() }
        DispatchQueue.global(qos: .userInitiated).async {
            var menus: [String] = []
            for app in apps {
                let ax = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(ax, 0.3)
                guard let bar = element(attribute(ax, kAXMenuBarAttribute)) else { continue }
                var budget = 4000
                for title in menuMatches(bar, keys, depth: 6, budget: &budget) { menus.append("\(app.localizedName ?? "App"): \(title)") }
            }
            DispatchQueue.main.async { completion(found + Array(Set(menus)).sorted()) }
        }
    }

    static func menuMatches(_ node: AXUIElement, _ keys: [Hotkey], depth: Int, budget: inout Int) -> [String] {
        guard depth > 0, budget > 0, let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        var result: [String] = []
        for child in children {
            budget -= 1
            if budget <= 0 { break }
            let char = attribute(child, kAXMenuItemCmdCharAttribute) as? String
            let virtualKey = (attribute(child, kAXMenuItemCmdVirtualKeyAttribute) as? NSNumber)?.intValue
            if char != nil || virtualKey != nil {
                let mods = (attribute(child, kAXMenuItemCmdModifiersAttribute) as? NSNumber)?.intValue ?? 0
                let hit = keys.contains { h in
                    let sameMods = (mods & 8 == 0) == (h.cmd != .none) && (mods & 1 != 0) == h.shift && (mods & 2 != 0) == (h.opt != .none) && (mods & 4 != 0) == h.ctrl
                    let sameKey = virtualKey.map { Int64($0) == h.key } ?? (char?.uppercased() == h.name.uppercased())
                    return sameMods && sameKey
                }
                if hit, let title = attribute(child, kAXTitleAttribute) as? String, !title.isEmpty { result.append(title) }
            }
            result += menuMatches(child, keys, depth: depth - 1, budget: &budget)
        }
        return result
    }
}

// MARK: Botón que graba atajos

final class RecorderButton: NSButton {
    var hotkey: Hotkey? { didSet { refresh() } }
    var onRecord: ((Hotkey?) -> Void)?
    // Ajusta o rechaza lo grabado (nil = tecla no válida: pita y sigue grabando).
    var accept: (Hotkey) -> Hotkey? = { $0 }
    var allowsClear = true
    // Qué falta cuando la tecla no sirve (por ejemplo "Press 1–5").
    var hint = "Add ⌘, ⌥ or ⌃"
    private var recording = false {
        didSet {
            shortcutRecording = recording
            if recording { activeRecorder = self } else if activeRecorder === self { activeRecorder = nil }
            refresh()
        }
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func refresh() { title = recording ? "Type shortcut…" : (hotkey?.display ?? "Record Shortcut") }
    override func mouseDown(with event: NSEvent) { recording = true; window?.makeFirstResponder(self) }
    override func resignFirstResponder() -> Bool { recording = false; return super.resignFirstResponder() }
    // Si la ventana deja de estar al frente, deja de grabar (si no, se tragaría las teclas de otras apps).
    override func viewDidMoveToWindow() {
        NotificationCenter.default.removeObserver(self)
        if let w = window { NotificationCenter.default.addObserver(self, selector: #selector(stop), name: NSWindow.didResignKeyNotification, object: w) }
    }
    @objc func stop() { if recording { recording = false } }
    // Las teclas llegan desde el event tap de WindowSwitch, antes que macOS, así se pueden grabar ⌘Tab o ⌃ + número.
    func capture(keyDown: Bool, keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
        guard recording else { return }
        let mods = flags.intersection([.command, .option, .control, .shift])
        if !keyDown {
            let live = Hotkey(key: -1, name: "", cmd: Hotkey.side(UInt64(flags.rawValue), flags.contains(.command), left: 0x08, right: 0x10),
                              opt: Hotkey.side(UInt64(flags.rawValue), flags.contains(.option), left: 0x20, right: 0x40),
                              ctrl: flags.contains(.control), shift: flags.contains(.shift)).modifierText
            title = live.isEmpty ? "Type shortcut…" : live + " + …"
            return
        }
        if mods.isEmpty && keyCode == 53 { recording = false; return }
        if mods.isEmpty && allowsClear && (keyCode == 51 || keyCode == 117) { recording = false; onRecord?(nil); return }
        guard let recorded = Hotkey(keyCode: keyCode, flags: flags, characters: characters), let h = accept(recorded) else {
            NSSound.beep(); title = hint; return
        }
        recording = false
        onRecord?(h)
    }
}
weak var activeRecorder: RecorderButton?

// MARK: Ventana de atajos

final class ShortcutsWindow: NSObject {
    static let shared = ShortcutsWindow()
    var window: NSWindow?
    // Anchos de columna, iguales en encabezados y filas.
    let appColumn: CGFloat = 220, shortcutColumn: CGFloat = 200, modeColumn: CGFloat = 170

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "WindowSwitch Shortcuts"
            w.isReleasedWhenClosed = false
            window = w
            rebuild()
            w.center()
        } else {
            rebuild()
        }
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
    func row(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let r = NSStackView(views: views); r.orientation = .horizontal; r.spacing = spacing; r.alignment = .centerY; return r
    }
    func fixed(_ view: NSView, _ width: CGFloat) -> NSView { view.widthAnchor.constraint(equalToConstant: width).isActive = true; return view }
    func recorder(_ hotkey: Hotkey?) -> RecorderButton {
        let r = RecorderButton(title: "", target: nil, action: nil)
        r.bezelStyle = .rounded
        r.hotkey = hotkey
        r.widthAnchor.constraint(equalToConstant: shortcutColumn).isActive = true
        return r
    }

    func rebuild() {
        guard let window = window else { return }
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Sección 1: apps
        let appsTitle = label("App Shortcuts", bold: true, size: 15)
        stack.addArrangedSubview(appsTitle)
        stack.addArrangedSubview(row([label("App", color: .secondaryLabelColor, width: appColumn), label("Shortcut", color: .secondaryLabelColor, width: shortcutColumn), label("If Already Open", color: .secondaryLabelColor, width: modeColumn)]))
        for (index, item) in AppShortcutStore.shared.items.enumerated() {
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: item.url.path))
            icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
            let app = fixed(row([icon, label(item.name)], spacing: 8), appColumn)
            let shortcut = recorder(item.hotkey)
            shortcut.onRecord = { [weak self] h in self?.assign(h, to: index) }
            let mode = NSPopUpButton(frame: .zero, pullsDown: false)
            mode.addItems(withTitles: ["Bring to Front", "New Window (⌘N)"])
            mode.selectItem(at: item.newWindow ? 1 : 0)
            mode.tag = index; mode.target = self; mode.action = #selector(changeMode(_:))
            let remove = NSButton(title: "Remove", target: self, action: #selector(remove(_:)))
            remove.tag = index
            stack.addArrangedSubview(row([app, shortcut, fixed(mode, modeColumn), remove]))
        }
        let addRow = row([NSButton(title: "Add App…", target: self, action: #selector(add)),
                          label("Click a shortcut and press the new keys. Esc cancels, Delete clears.", size: 11, color: .secondaryLabelColor)])
        stack.addArrangedSubview(addRow)
        stack.setCustomSpacing(8, after: appsTitle)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])

        let line = NSBox(); line.boxType = .separator
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.setCustomSpacing(28, after: addRow)
        stack.setCustomSpacing(28, after: line)

        // Sección 2: ventanas
        let windowsTitle = label("Window Shortcuts", bold: true, size: 15)
        stack.addArrangedSubview(windowsTitle)
        stack.setCustomSpacing(8, after: windowsTitle)
        stack.addArrangedSubview(row([label("Action", color: .secondaryLabelColor, width: appColumn), label("Shortcut", color: .secondaryLabelColor, width: shortcutColumn), label("Notes", color: .secondaryLabelColor)]))
        let moveOn = UserDefaults.standard.object(forKey: "moveToDesktop") as? Bool ?? true
        let rows: [(String, String, Hotkey, String)] = [
            ("Switch Windows", "switcher", WindowShortcuts.switcher, "Hold, press Tab; ⇧ back, Esc cancels"),
            ("Move Window to Desktop", "move", WindowShortcuts.move, moveOn ? "Creates the desktop if missing" : "Off (turn on in the ⇥ menu)"),
            ("Retile Now", "retile", WindowShortcuts.retile, "Re-tiles the windows of this desktop"),
            ("Arrange Desktops", "arrange", WindowShortcuts.arrange, "Opens closed apps, sorts windows; Esc stops"),
            ("Go to Desktop", "desktop", WindowShortcuts.desktop, "macOS Switch to Desktop 1–5")]
        for (title, kind, hotkey, note) in rows {
            let shortcut = recorder(hotkey)
            shortcut.allowsClear = false
            shortcut.hint = kind == "switcher" ? "Hold modifiers + Tab" : (WindowShortcuts.anyKeyKinds.contains(kind) ? "Add ⌘, ⌥ or ⌃" : "Hold modifiers + 1–5")
            shortcut.accept = { h in ShortcutsWindow.normalize(h, kind) }
            shortcut.onRecord = { [weak self] h in if let h = h { self?.assignWindow(h, kind) } }
            stack.addArrangedSubview(row([label(title, width: appColumn), shortcut, label(note, size: 12, color: .secondaryLabelColor)]))
        }
        let restoreRow = row([NSButton(title: "Restore Defaults", target: self, action: #selector(restoreDefaults)),
                              label("Click, hold the new modifiers and press Tab, a number 1–5 or a key.", size: 11, color: .secondaryLabelColor)])
        stack.addArrangedSubview(restoreRow)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])

        let line2 = NSBox(); line2.boxType = .separator
        stack.addArrangedSubview(line2)
        line2.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.setCustomSpacing(28, after: restoreRow)
        stack.setCustomSpacing(28, after: line2)

        // Sección 3: escritorios al arrancar
        let desktopsTitle = label("Desktops", bold: true, size: 15)
        stack.addArrangedSubview(desktopsTitle)
        stack.setCustomSpacing(8, after: desktopsTitle)
        stack.addArrangedSubview(row([label("Desktop", color: .secondaryLabelColor, width: 60), label("App", color: .secondaryLabelColor, width: appColumn + 80),
                                      label("Command (Ghostty only)", color: .secondaryLabelColor, width: modeColumn + 48)]))
        for (index, item) in DesktopStore.shared.items.enumerated() {
            let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: item.url.path))
            icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
            let name = label(item.installed ? item.name : "\(item.name) (not installed)", color: item.installed ? .labelColor : .secondaryLabelColor)
            let app = fixed(row([icon, name], spacing: 8), appColumn)
            let change = NSButton(title: "Change…", target: self, action: #selector(changeDesktopApp(_:)))
            change.tag = index
            let command = NSTextField(string: item.command)
            command.placeholderString = item.acceptsCommand ? "e.g. herdr" : ""
            command.isEnabled = item.acceptsCommand
            command.tag = index; command.target = self; command.action = #selector(changeCommand(_:))
            command.delegate = self
            let remove = NSButton(title: "Remove", target: self, action: #selector(removeDesktop(_:)))
            remove.tag = index
            stack.addArrangedSubview(row([label("\(index + 1)", width: 60), app, fixed(change, 68), fixed(command, modeColumn + 48), remove]))
        }
        let addDesktop = NSButton(title: "Add Desktop…", target: self, action: #selector(addDesktopApp))
        addDesktop.isEnabled = DesktopStore.shared.items.count < DesktopStore.maxDesktops
        let atLaunch = NSButton(checkboxWithTitle: "Set Up Desktops at Launch", target: self, action: #selector(toggleSetupDesktops(_:)))
        atLaunch.state = DesktopStore.shared.enabled ? .on : .off
        let keepOrder = NSButton(checkboxWithTitle: "Keep Desktops in Order", target: self, action: #selector(toggleKeepOrder(_:)))
        keepOrder.state = DesktopStore.shared.keepOrder ? .on : .off
        keepOrder.toolTip = "Turns off macOS \"Automatically rearrange Spaces based on most recent use\" (restarts the Dock once)."
        let desktopsRow = row([addDesktop, atLaunch, label("Opens each app on its desktop if it isn't running. Up to 5.", size: 11, color: .secondaryLabelColor)])
        stack.addArrangedSubview(desktopsRow)
        stack.setCustomSpacing(16, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        let others = NSPopUpButton(frame: .zero, pullsDown: false)
        others.addItems(withTitles: (1...DesktopStore.maxDesktops).map { "Desktop \($0)" } + ["Leave Alone"])
        let current = DesktopStore.shared.othersDesktop
        others.selectItem(at: current >= 1 && current <= DesktopStore.maxDesktops ? current - 1 : DesktopStore.maxDesktops)
        others.target = self; others.action = #selector(changeOthers(_:))
        let arrangeLaunch = NSButton(checkboxWithTitle: "Arrange at Launch", target: self, action: #selector(toggleArrangeAtLaunch(_:)))
        arrangeLaunch.state = DesktopStore.shared.arrangeAtLaunch ? .on : .off
        stack.addArrangedSubview(row([label("Other Apps:"), others, arrangeLaunch, keepOrder]))

        let container = FlippedView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -24)])
        let fit = container.fittingSize

        // Todo el contenido va en un scroll: si no cabe en la pantalla, la ventana se limita a su alto y se desplaza.
        let previous = (window.contentView as? NSScrollView)?.contentView.bounds.origin
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        container.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = container
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            container.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            container.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)])
        window.contentView = scroll

        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let height = min(fit.height, max(200, screen - chrome))
        window.contentMinSize = NSSize(width: fit.width, height: min(200, fit.height))
        window.contentMaxSize = NSSize(width: fit.width, height: fit.height)
        window.setContentSize(NSSize(width: fit.width, height: height))
        if let previous = previous {
            scroll.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: previous)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    // Solo cuentan los modificadores: la tecla debe ser Tab (cambiar ventanas) o un número 1–5.
    static func normalize(_ h: Hotkey, _ kind: String) -> Hotkey? {
        var h = h
        if kind == "switcher" {
            guard h.key == 48, !h.shift else { return nil }
            return h
        }
        if WindowShortcuts.anyKeyKinds.contains(kind) { return h }
        guard digitKeys.contains(h.key) else { return nil }
        h.key = digitKeys[0]; h.name = "1–5"
        if kind == "desktop" {
            if h.cmd != .none { h.cmd = .any }
            if h.opt != .none { h.opt = .any }
        }
        return h
    }

    func confirm(_ title: String, _ conflicts: [String], _ consequence: String) -> Bool {
        guard !conflicts.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = conflicts.map { "• " + $0 }.joined(separator: "\n") + "\n\n" + consequence
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func assign(_ h: Hotkey?, to index: Int) {
        guard AppShortcutStore.shared.items.indices.contains(index) else { return }
        guard let h = h else { AppShortcutStore.shared.items[index].hotkey = nil; rebuild(); return }
        ConflictChecker.check([h], skip: "row:\(index)") { [weak self] conflicts in
            guard let self = self, AppShortcutStore.shared.items.indices.contains(index) else { return }
            let name = AppShortcutStore.shared.items[index].name
            if self.confirm("\(h.display) is already in use", conflicts, "If you use it anyway, this shortcut will open \(name) instead.") {
                AppShortcutStore.shared.items[index].hotkey = h
            }
            self.rebuild()
        }
    }

    func assignWindow(_ h: Hotkey, _ kind: String) {
        // Mover ventana usa por dentro el atajo de Go to Desktop: no pueden ser iguales.
        let other = kind == "move" ? WindowShortcuts.desktop : (kind == "desktop" ? WindowShortcuts.move : nil)
        if let other = other, other.overlaps(h) {
            let alert = NSAlert()
            alert.messageText = "\(h.display) can't be used here"
            alert.informativeText = "Move Window to Desktop and Go to Desktop need different shortcuts."
            alert.runModal()
            rebuild(); return
        }
        var keys = [h]
        if kind == "switcher" { var back = h; back.shift = true; keys.append(back) } else if !WindowShortcuts.anyKeyKinds.contains(kind) { keys = WindowShortcuts.digits(h) }
        ConflictChecker.check(keys, skip: kind) { [weak self] conflicts in
            guard let self = self else { return }
            if self.confirm("\(h.display) is already in use", conflicts, "If you use it anyway, WindowSwitch will use it instead.") {
                switch kind {
                case "switcher": WindowShortcuts.switcher = h
                case "move": WindowShortcuts.move = h
                case "retile": WindowShortcuts.retile = h
                case "arrange": WindowShortcuts.arrange = h
                default: WindowShortcuts.desktop = h
                }
            }
            self.rebuild()
        }
    }

    @objc func restoreDefaults() {
        WindowShortcuts.switcher = WindowShortcuts.defaultSwitcher
        WindowShortcuts.move = WindowShortcuts.defaultMove
        WindowShortcuts.retile = WindowShortcuts.defaultRetile
        WindowShortcuts.arrange = WindowShortcuts.defaultArrange
        WindowShortcuts.desktop = WindowShortcuts.defaultDesktop
        rebuild()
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
    func pickApp() -> (id: String, path: String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { return nil }
        return (id, url.path)
    }
    @objc func add() {
        guard let app = pickApp() else { return }
        AppShortcutStore.shared.items.append(AppShortcut(bundleID: app.id, path: app.path, hotkey: nil, newWindow: false))
        rebuild()
    }
    @objc func addDesktopApp() {
        guard DesktopStore.shared.items.count < DesktopStore.maxDesktops, let app = pickApp() else { return }
        DesktopStore.shared.items.append(DesktopApp(bundleID: app.id, path: app.path, command: ""))
        rebuild()
    }
    @objc func changeDesktopApp(_ sender: NSButton) {
        guard DesktopStore.shared.items.indices.contains(sender.tag), let app = pickApp() else { return }
        DesktopStore.shared.items[sender.tag] = DesktopApp(bundleID: app.id, path: app.path, command: "")
        rebuild()
    }
    @objc func removeDesktop(_ sender: NSButton) {
        guard DesktopStore.shared.items.indices.contains(sender.tag) else { return }
        DesktopStore.shared.items.remove(at: sender.tag)
        rebuild()
    }
    @objc func changeCommand(_ sender: NSTextField) {
        guard DesktopStore.shared.items.indices.contains(sender.tag) else { return }
        DesktopStore.shared.items[sender.tag].command = sender.stringValue.trimmingCharacters(in: .whitespaces)
    }
    @objc func toggleSetupDesktops(_ sender: NSButton) { DesktopStore.shared.enabled = sender.state == .on }
    @objc func toggleArrangeAtLaunch(_ sender: NSButton) { DesktopStore.shared.arrangeAtLaunch = sender.state == .on }
    @objc func changeOthers(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        DesktopStore.shared.othersDesktop = i < DesktopStore.maxDesktops ? i + 1 : 0
    }
    @objc func toggleKeepOrder(_ sender: NSButton) {
        let keep = sender.state == .on
        DesktopStore.shared.keepOrder = keep
        delegate.moveQueue.async { applySpaceOrder(keep: keep) }
    }
}

// Vista con el origen arriba, para que el scroll empiece por la parte de arriba.
final class FlippedView: NSView { override var isFlipped: Bool { true } }

// Guarda el comando mientras se escribe (sin tener que pulsar Return).
extension ShortcutsWindow: NSTextFieldDelegate {
    func controlTextDidChange(_ note: Notification) {
        if let field = note.object as? NSTextField { changeCommand(field) }
    }
}
