import AppKit
import ApplicationServices
import ServiceManagement
import os
// Registro de Arrange Desktops y Move Window: log show --predicate 'subsystem == "local.windowswitch"'
let moveLog = Logger(subsystem: "local.windowswitch", category: "move")

struct Entry {
    let app: NSRunningApplication
    let window: AXUIElement
    let title: String
}
func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
    return value
}
func frameOf(_ element: AXUIElement) -> CGRect? {
    guard let p = attribute(element, kAXPositionAttribute), let s = attribute(element, kAXSizeAttribute),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: point, size: size)
}
func element(_ ref: CFTypeRef?) -> AXUIElement? {
    guard let ref = ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
    return (ref as! AXUIElement)
}
func find(_ root: AXUIElement, identifier: String, depth: Int) -> AXUIElement? {
    if attribute(root, "AXIdentifier") as? String == identifier { return root }
    guard depth > 0, let children = attribute(root, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
    for child in children { if let found = find(child, identifier: identifier, depth: depth - 1) { return found } }
    return nil
}
// Función interna de macOS, solo de lectura: lista los escritorios de cada pantalla. No hay API pública equivalente.
@_silgen_name("CGSMainConnectionID") func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces") func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> CFArray
// También de solo lectura: en qué escritorio está cada ventana.
@_silgen_name("CGSCopySpacesForWindows") func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> CFArray
// Teclas 1…5 de la fila de números. Los modificadores de cada atajo están en WindowShortcuts (AppShortcuts.swift).
let digitKeys: [Int64] = [18, 19, 20, 21, 23]
struct Desktops { let count: Int; let current: Int }
final class Switcher: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var tap: CFMachPort?
    var panel: NSPanel?
    var entries: [Entry] = []
    var selected = 0
    var active = false
    var steps = 0
    var releasedEarly = false
    var base = -1
    var seen: [AXUIElement] = []
    var recent: [AXUIElement] = []
    var generation = 0
    // Las consultas de Accessibility van en segundo plano para que una app lenta no congele el teclado.
    let axQueue = DispatchQueue(label: "local.windowswitch.ax", qos: .userInteractive)
    var status: NSStatusItem?
    let permItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status?.button?.title = "⇥"
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(permItem)
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        menu.addItem(login)
        let remember = NSMenuItem(title: "Start at Last Used Window", action: #selector(toggleRemember(_:)), keyEquivalent: "")
        remember.target = self
        remember.state = rememberLast ? .on : .off
        menu.addItem(remember)
        let move = NSMenuItem(title: "Move Window to Desktop (Right ⌘⌥ 1–5)", action: #selector(toggleMove(_:)), keyEquivalent: "")
        move.target = self
        move.state = moveEnabled ? .on : .off
        menu.addItem(move)
        let tile = NSMenuItem(title: "Tile Windows", action: #selector(toggleTile(_:)), keyEquivalent: "")
        tile.target = self
        tile.state = Tiler.shared.enabled ? .on : .off
        menu.addItem(tile)
        let marginItem = NSMenuItem(title: "Tile Margin", action: nil, keyEquivalent: "")
        let marginMenu = NSMenu()
        for value in Tiler.margins {
            let item = NSMenuItem(title: "\(value) pt", action: #selector(setMargin(_:)), keyEquivalent: "")
            item.target = self; item.tag = value
            item.state = Int(Tiler.gap) == value ? .on : .off
            marginMenu.addItem(item)
        }
        marginItem.submenu = marginMenu
        menu.addItem(marginItem)
        let retile = NSMenuItem(title: "Retile Now", action: #selector(retileNow), keyEquivalent: "")
        retile.target = self
        menu.addItem(retile)
        let arrangeItem = NSMenuItem(title: "Arrange Desktops", action: #selector(arrangeDesktops), keyEquivalent: "")
        arrangeItem.target = self
        menu.addItem(arrangeItem)
        let shortcuts = NSMenuItem(title: "App Shortcuts…", action: #selector(showShortcuts), keyEquivalent: "")
        shortcuts.target = self
        menu.addItem(shortcuts)
        let help = NSMenuItem(title: "Help…", action: #selector(showHelp), keyEquivalent: "")
        help.target = self
        menu.addItem(help)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit WindowSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        permItem.target = self
        login.target = self
        status?.menu = menu
        if !UserDefaults.standard.bool(forKey: "loginConfigured") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "loginConfigured")
        }
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        // macOS publica este aviso cuando cambian los permisos de Accessibility: activar sin reiniciar la app.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.enable(prompt: false); Tiler.shared.start() }
        }
        enable(prompt: true)
        // Sin permiso (o con un permiso viejo que ya no sirve): abre la ayuda con los pasos.
        if !HelpWindow.active { HelpWindow.shared.show(auto: true) }
        Tiler.shared.start()
        if moveEnabled { let mods = WindowShortcuts.desktop.systemModifiers; moveQueue.async { setupDesktopShortcuts(mods) } }
        if DesktopStore.shared.keepOrder { moveQueue.async { applySpaceOrder(keep: true) } }
        let store = DesktopStore.shared, setUp = store.enabled, arrangeOn = store.arrangeAtLaunch
        if setUp || arrangeOn, AXIsProcessTrusted() {
            let items = store.items, others = store.othersDesktop, mods = WindowShortcuts.desktop.systemModifiers, flags = WindowShortcuts.desktop.cgFlags
            if arrangeOn { arranging = true; arrangeCancelled = false }
            moveQueue.async { [weak self] in
                if setUp { self?.setUpDesktops(items, modifiers: mods, flags: flags, atLogin: true) }
                if arrangeOn {
                    setupDesktopShortcuts(mods)
                    if !setUp { sleep(3) }
                    self?.arrange(items, others: others, flags: flags, returnTo: 1)
                    DispatchQueue.main.async { self?.arranging = false }
                }
            }
        }
    }
    // MARK: Escritorios al arrancar
    // Crea los escritorios que falten en la pantalla principal y abre en cada uno su app, solo si no está abierta.
    // Al iniciar sesión espera a que macOS termine de arrancar y termina en el 1; desde el atajo se queda donde acabe (Arrange vuelve después).
    func setUpDesktops(_ items: [DesktopApp], modifiers: Int, flags: CGEventFlags, atLogin: Bool) {
        func missing() -> [(offset: Int, element: DesktopApp)] {
            items.enumerated().filter { $0.offset < digitKeys.count && $0.element.installed &&
                NSRunningApplication.runningApplications(withBundleIdentifier: $0.element.bundleID).isEmpty }
        }
        guard !missing().isEmpty else { return }
        setupDesktopShortcuts(modifiers)
        if atLogin { sleep(3) } // deja que el Dock y las apps que macOS reabre al iniciar sesión terminen de arrancar
        let pending = missing()
        guard let last = pending.last?.offset else { return }
        let screen = CGDisplayBounds(CGMainDisplayID())
        if let spaces = desktops(at: screen), spaces.count < last + 1 { _ = addDesktops(last + 1 - spaces.count) }
        let available = desktops(at: screen)?.count ?? 0
        for (index, item) in pending where index < available {
            if DispatchQueue.main.sync(execute: { arrangeCancelled }) { break }
            guard NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID).isEmpty else { continue }
            SpaceJumper.go(to: index + 1, flags: flags)
            usleep(800_000)
            launch(item)
            // Espera su primera ventana en pantalla (hasta 15 s) antes de cambiar de escritorio, para que no aparezca en otro.
            for _ in 0..<60 {
                usleep(250_000)
                if let app = NSRunningApplication.runningApplications(withBundleIdentifier: item.bundleID).first,
                   SpaceJumper.windows(of: app.processIdentifier).contains(where: { $0.onscreen }) { break }
            }
            usleep(500_000)
        }
        if atLogin { SpaceJumper.go(to: 1, flags: flags) }
    }
    // MARK: Arrange Desktops
    var arranging = false
    var arrangeCancelled = false
    // Igual que al arrancar: crea los escritorios que falten, abre las apps cerradas en el suyo,
    // acomoda las ventanas y vuelve al escritorio donde estabas.
    @objc func arrangeDesktops() {
        guard !arranging, AXIsProcessTrusted() else { NSSound.beep(); return }
        arranging = true; arrangeCancelled = false
        let items = DesktopStore.shared.items, others = DesktopStore.shared.othersDesktop
        let mods = WindowShortcuts.desktop.systemModifiers, flags = WindowShortcuts.desktop.cgFlags
        moveQueue.async { [weak self] in
            let start = SpaceJumper.currentDesktop()
            self?.setUpDesktops(items, modifiers: mods, flags: flags, atLogin: false)
            self?.arrange(items, others: others, flags: flags, returnTo: start)
            DispatchQueue.main.async { self?.arranging = false }
        }
    }
    // IDs de los escritorios normales de la pantalla principal, en orden.
    func mainSpaceIDs() -> [Int] {
        let uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID()).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
        guard let list = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]], !list.isEmpty else { return [] }
        let entry = list.first { ($0["Display Identifier"] as? String) == uuid } ?? list[0]
        return (entry["Spaces"] as? [[String: Any]] ?? []).filter { ($0["type"] as? Int) == 0 }.compactMap { $0["ManagedSpaceID"] as? Int }
    }
    // Manda cada ventana al escritorio de su app (sección Desktops); las de otras apps, al de sobras (0 = no tocarlas).
    // Una ventana a la vez, agrupadas por escritorio de origen para saltar lo menos posible. Esc cancela.
    func arrange(_ items: [DesktopApp], others: Int, flags: CGEventFlags, returnTo: Int?) {
        let start = SpaceJumper.currentDesktop()
        var target: [String: Int] = [:]
        for (i, item) in items.enumerated() where i < digitKeys.count && target[item.bundleID] == nil { target[item.bundleID] = i + 1 }
        let me = getpid()
        let apps = DispatchQueue.main.sync {
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && !$0.isHidden && $0.processIdentifier != me }
        }
        let spaces = mainSpaceIDs()
        struct Job { let app: NSRunningApplication; let window: Int; let from: Int; let to: Int }
        var jobs: [Job] = []
        for app in apps {
            let to = target[app.bundleIdentifier ?? ""] ?? others
            guard to >= 1, to <= digitKeys.count else { continue }
            for w in SpaceJumper.windows(of: app.processIdentifier) {
                guard let s = w.space, let i = spaces.firstIndex(of: s), i < digitKeys.count, i + 1 != to else { continue }
                jobs.append(Job(app: app, window: w.id, from: i + 1, to: to))
            }
        }
        moveLog.info("arrange start: \(jobs.count) windows to move, \(spaces.count) desktops")
        if !jobs.isEmpty, let needed = jobs.map({ $0.to }).max() {
            if spaces.count < needed { _ = addDesktops(needed - spaces.count) }
            if mainSpaceIDs().count >= needed {
                for job in jobs.sorted(by: { $0.from < $1.from }) {
                    if DispatchQueue.main.sync(execute: { arrangeCancelled }) { break }
                    if SpaceJumper.currentDesktop() != job.from { SpaceJumper.go(to: job.from, flags: flags); usleep(500_000) }
                    let name = job.app.localizedName ?? "?"
                    guard focus(job.app, window: job.window) else {
                        moveLog.error("arrange \(name, privacy: .public) window \(job.window): could not focus on desktop \(job.from)"); continue
                    }
                    let ok = performMove(app: job.app, desktop: job.to)
                    usleep(300_000)
                    let now = SpaceJumper.windows(of: job.app.processIdentifier).first { $0.id == job.window }?.space.flatMap { mainSpaceIDs().firstIndex(of: $0) }.map { $0 + 1 }
                    moveLog.info("arrange \(name, privacy: .public) window \(job.window): \(job.from) -> \(job.to) moved=\(ok) now=\(now ?? 0)")
                }
            } else { DispatchQueue.main.async { NSSound.beep() } }
        }
        if let back = returnTo ?? start, SpaceJumper.currentDesktop() != back { SpaceJumper.go(to: back, flags: flags) }
    }
    // Trae al frente esa ventana concreta (debe estar en el escritorio actual). false si no se puede mover.
    func focus(_ app: NSRunningApplication, window id: Int) -> Bool {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        guard let windows = attribute(ax, kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.first(where: { var wid: CGWindowID = 0; return _AXUIElementGetWindow($0, &wid) == .success && Int(wid) == id }),
              attribute(window, kAXMinimizedAttribute) as? Bool != true, attribute(window, "AXFullScreen") as? Bool != true else { return false }
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
            DispatchQueue.main.sync { _ = app.activate(options: []) }
            usleep(50_000)
        }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(ax, kAXFocusedWindowAttribute as CFString, window)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        usleep(250_000)
        return true
    }
    func launch(_ item: DesktopApp) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        var parts = item.command.split(separator: " ").map(String.init)
        if item.acceptsCommand, !parts.isEmpty {
            parts[0] = Switcher.resolve(parts[0])
            config.arguments = ["-e"] + parts
        }
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: item.url, configuration: config) { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 10)
    }
    // Las apps abiertas al iniciar sesión no heredan el PATH de la terminal: busca el comando en las carpetas habituales.
    static func resolve(_ command: String) -> String {
        if command.contains("/") { return (command as NSString).expandingTildeInPath }
        let home = NSHomeDirectory()
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.cargo/bin", "/usr/bin", "/bin"] {
            let path = "\(dir)/\(command)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return command
    }
    @objc func retileNow() { if Tiler.shared.enabled { Tiler.shared.schedule(0) } else { NSSound.beep() } }
    @objc func showShortcuts() { ShortcutsWindow.shared.show() }
    @objc func toggleTile(_ item: NSMenuItem) {
        UserDefaults.standard.set(!Tiler.shared.enabled, forKey: "tileWindows")
        item.state = Tiler.shared.enabled ? .on : .off
        if Tiler.shared.enabled { Tiler.shared.start() } else { Tiler.shared.stop() }
    }
    @objc func setMargin(_ item: NSMenuItem) {
        UserDefaults.standard.set(item.tag, forKey: "tileMargin")
        item.menu?.items.forEach { $0.state = $0.tag == item.tag ? .on : .off }
        Tiler.shared.schedule(0)
    }
    var swallowedKeys: Set<Int64> = []
    // MARK: Mover ventana a otro escritorio
    var moveEnabled: Bool { UserDefaults.standard.object(forKey: "moveToDesktop") as? Bool ?? true }
    var moving = false
    let moveQueue = DispatchQueue(label: "local.windowswitch.move", qos: .userInitiated)
    @objc func toggleMove(_ item: NSMenuItem) {
        UserDefaults.standard.set(!moveEnabled, forKey: "moveToDesktop")
        item.state = moveEnabled ? .on : .off
        if moveEnabled { let mods = WindowShortcuts.desktop.systemModifiers; moveQueue.async { setupDesktopShortcuts(mods) } }
    }
    func moveFocusedWindow(to desktop: Int) {
        guard !moving, let app = NSWorkspace.shared.frontmostApplication else { NSSound.beep(); return }
        moving = true
        moveQueue.async { [weak self] in
            let ok = self?.performMove(app: app, desktop: desktop) ?? false
            DispatchQueue.main.async { self?.moving = false; if !ok { NSSound.beep() } }
        }
    }
    func performMove(app: NSRunningApplication, desktop: Int) -> Bool {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.5)
        guard let window = element(attribute(ax, kAXFocusedWindowAttribute)),
              attribute(window, "AXFullScreen") as? Bool != true,
              let frame = frameOf(window), var spaces = desktops(at: frame) else {
            moveLog.error("move \(app.localizedName ?? "?", privacy: .public): no focused window / full screen / no desktops"); return false
        }
        if spaces.current == desktop { return true }
        if spaces.count < desktop {
            guard addDesktops(desktop - spaces.count), let again = desktops(at: frame), again.count >= desktop else {
                moveLog.error("move \(app.localizedName ?? "?", privacy: .public): could not create desktop \(desktop)"); return false
            }
            spaces = again
        }
        guard let grip = gripPoint(window, frame) else {
            moveLog.error("move \(app.localizedName ?? "?", privacy: .public): no safe title-bar spot"); return false
        }
        let desktopFlags = DispatchQueue.main.sync { WindowShortcuts.desktop.cgFlags }
        let original = CGEvent(source: nil)?.location ?? grip
        let source = CGEventSource(stateID: .privateState)
        func mouse(_ type: CGEventType) {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: grip, mouseButton: .left)
            e?.flags = []; e?.setIntegerValueField(.mouseEventClickState, value: 1); e?.post(tap: .cghidEventTap)
            usleep(60_000)
        }
        mouse(.mouseMoved); mouse(.leftMouseDown); mouse(.leftMouseDragged)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(digitKeys[desktop - 1]), keyDown: down)
            e?.flags = desktopFlags; e?.post(tap: .cghidEventTap)
        }
        usleep(700_000)
        mouse(.leftMouseUp)
        // El punto de agarre puede caer sobre un menú que se abre al pasar el mouse (el lateral de WhatsApp).
        // Antes de regresar el puntero, lo desliza con movimientos reales a la mitad derecha de la ventana para que la app lo cierre.
        if let moved = frameOf(window) {
            let target = CGPoint(x: moved.minX + moved.width * 0.75, y: moved.midY)
            for step in 1...8 {
                let t = CGFloat(step) / 8
                let p = CGPoint(x: grip.x + (target.x - grip.x) * t, y: grip.y + (target.y - grip.y) * t)
                let e = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)
                e?.flags = []; e?.post(tap: .cghidEventTap)
                usleep(12_000)
            }
        }
        CGWarpMouseCursorPosition(original)
        // Tile Windows reacomodó al cambiar de escritorio mientras la ventana seguía arrastrada: otra vez, ya suelta.
        DispatchQueue.main.async { Tiler.shared.schedule(0.3) }
        return true
    }
    // Escritorios normales (sin apps en pantalla completa) de la pantalla donde está la ventana.
    func desktops(at frame: CGRect) -> Desktops? {
        var display = CGMainDisplayID(), found: CGDirectDisplayID = 0, n: UInt32 = 0
        if CGGetDisplaysWithPoint(CGPoint(x: frame.midX, y: frame.midY), 1, &found, &n) == .success, n > 0 { display = found }
        let uuid = CGDisplayCreateUUIDFromDisplayID(display).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? ""
        guard let list = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]], !list.isEmpty else { return nil }
        let entry = list.first { ($0["Display Identifier"] as? String) == uuid } ?? list[0]
        let normal = (entry["Spaces"] as? [[String: Any]] ?? []).filter { ($0["type"] as? Int) == 0 }
        let currentID = (entry["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
        let index = normal.firstIndex { ($0["ManagedSpaceID"] as? Int) == currentID }.map { $0 + 1 } ?? 0
        return Desktops(count: normal.count, current: index)
    }
    // Abre Mission Control, pulsa "+" las veces necesarias y lo cierra.
    func addDesktops(_ count: Int) -> Bool {
        // Mission Control vive en WindowManager en macOS recientes y en el Dock en versiones anteriores.
        let owners = ["com.apple.WindowManager", "com.apple.dock"].compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }.map { app -> AXUIElement in
            let ax = AXUIElementCreateApplication(app.processIdentifier); AXUIElementSetMessagingTimeout(ax, 1); return ax
        }
        guard !owners.isEmpty else { return false }
        func search(_ id: String, _ depth: Int) -> AXUIElement? {
            for ax in owners { if let found = find(ax, identifier: id, depth: depth) { return found } }
            return nil
        }
        DispatchQueue.main.sync { _ = NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app")) }
        var button: AXUIElement?
        for _ in 0..<40 {
            if let b = search("mc.spaces.add", 6) { button = b; break }
            usleep(50_000)
        }
        var ok = button != nil
        if let button = button {
            usleep(300_000)
            for _ in 0..<count {
                if AXUIElementPerformAction(button, kAXPressAction as CFString) != .success { ok = false; break }
                usleep(400_000)
            }
        }
        func open() -> Bool { search("mc.display", 3) != nil || search("mc", 3) != nil }
        func escape() { for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down); e?.flags = []; e?.post(tap: .cghidEventTap) } }
        if open() { escape() }
        // Espera a que Mission Control se cierre de verdad (si no, el siguiente arrastre falla); a los 1.5 s vuelve a pulsar Esc.
        var closed = false
        for i in 0..<30 {
            usleep(100_000)
            if !open() { closed = true; break }
            if i == 15 { escape() }
        }
        if !closed { moveLog.error("Mission Control did not close after adding desktops") }
        usleep(500_000)
        moveLog.info("addDesktops count=\(count) ok=\(ok) closed=\(closed)")
        return ok
    }
    // Punto de la barra de título donde "agarrar" la ventana: zona vacía, nunca un botón, pestaña o campo de texto.
    // Solo busca en el hueco a la derecha de los botones rojo/amarillo/verde (ahí no hay pestañas en Chrome,
    // VS Code, Obsidian, Finder ni Ghostty). Nunca botones, pestañas, campos ni el icono de carpeta. Sin hueco seguro: nil.
    func gripPoint(_ window: AXUIElement, _ frame: CGRect) -> CGPoint? {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        let start: CGPoint
        if let zoom = element(attribute(window, kAXZoomButtonAttribute)).flatMap(frameOf), zoom.width > 0 {
            start = CGPoint(x: zoom.maxX + 2, y: zoom.midY)
        } else {
            start = CGPoint(x: frame.minX + 70, y: frame.minY + 12)
        }
        let blocked: Set<String> = ["AXButton", "AXRadioButton", "AXCheckBox", "AXTextField", "AXTextArea", "AXPopUpButton", "AXMenuButton", "AXComboBox",
                                    "AXSearchField", "AXTabGroup", "AXLink", "AXSlider", "AXImage", "AXScrollArea", "AXIncrementor", "AXDisclosureTriangle"]
        let system = AXUIElementCreateSystemWide()
        for offset in stride(from: 0.0, through: 30.0, by: 2.0) {
            let point = CGPoint(x: start.x + offset, y: start.y)
            guard frame.contains(point) else { continue }
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let hit = hit else { continue }
            var hitPid: pid_t = 0
            AXUIElementGetPid(hit, &hitPid)
            let role = attribute(hit, kAXRoleAttribute) as? String ?? ""
            if hitPid == pid, !blocked.contains(role) { return point }
        }
        return nil
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        if let tap = tap, CGEvent.tapIsEnabled(tap: tap) {
            permItem.title = "WindowSwitch is active"; permItem.action = nil
        } else {
            permItem.title = "Grant Accessibility Permission…"; permItem.action = #selector(grant)
        }
    }
    @objc func grant() {
        if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true); return }
        enable(prompt: false)
        if tap == nil { HelpWindow.shared.show() }
    }
    @objc func showHelp() { HelpWindow.shared.show() }
    @objc func toggleLogin(_ item: NSMenuItem) {
        if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() } else { try? SMAppService.mainApp.register() }
        item.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
    // Si está activo, el primer ⌘Tab selecciona la última ventana usada; si no, la siguiente en orden alfabético.
    var rememberLast: Bool { UserDefaults.standard.object(forKey: "rememberLast") as? Bool ?? true }
    @objc func toggleRemember(_ item: NSMenuItem) {
        UserDefaults.standard.set(!rememberLast, forKey: "rememberLast")
        item.state = rememberLast ? .on : .off
    }
    func touch(_ window: AXUIElement) {
        recent.removeAll { CFEqual($0, window) }
        recent.insert(window, at: 0)
    }
    func enable(prompt: Bool) {
        if tap != nil { return }
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, context in
            guard let context = context else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<Switcher>.fromOpaque(context).takeUnretainedValue()
            return owner.handle(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        // Si no se pudo crear, la ventana de ayuda (que abre el arranque) explica qué revisar.
        guard let tap = tap else { return }
        if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }; cancel(); return Unmanaged.passUnretained(event)
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        // Grabando un atajo en la ventana de atajos: las teclas van al botón y no llegan a macOS ni a otras apps.
        if shortcutRecording {
            if type == .keyDown || type == .flagsChanged {
                let down = type == .keyDown, code = UInt16(key)
                let ns = NSEvent(cgEvent: event)
                let flags = ns?.modifierFlags ?? [], chars = down ? ns?.charactersIgnoringModifiers : nil
                DispatchQueue.main.async { activeRecorder?.capture(keyDown: down, keyCode: code, flags: flags, characters: chars) }
                if down { return nil }
            }
            return Unmanaged.passUnretained(event)
        }
        // Atajos de la tabla App Shortcuts: abren la app y la tecla no llega a la app de enfrente.
        if !active && type == .keyDown, let shortcut = AppShortcutStore.shared.match(key, event.flags) {
            swallowedKeys.insert(key)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { AppLauncher.launch(shortcut) }
            return nil
        }
        // Esc detiene Arrange Desktops.
        if arranging && type == .keyDown && key == 53 { arrangeCancelled = true; return nil }
        // Arrange Desktops (por defecto ⌘⌥ derechos + D).
        if !active && type == .keyDown, WindowShortcuts.arrange.matches(key, event.flags) {
            swallowedKeys.insert(key)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { DispatchQueue.main.async { [weak self] in self?.arrangeDesktops() } }
            return nil
        }
        // Retile Now (por defecto ⌘⌥ derechos + T): reacomoda las ventanas del escritorio actual.
        if !active && type == .keyDown, Tiler.shared.enabled, WindowShortcuts.retile.matches(key, event.flags) {
            swallowedKeys.insert(key)
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { DispatchQueue.main.async { Tiler.shared.schedule(0) } }
            return nil
        }
        if type == .keyUp, swallowedKeys.remove(key) != nil { return nil }
        // Mover ventana (por defecto ⌘⌥ derechos + 1…5). Con otras teclas pasa normal a la app.
        if (type == .keyDown || type == .keyUp), moveEnabled, let index = digitKeys.firstIndex(of: key) {
            var move = WindowShortcuts.move; move.key = key
            if move.matches(key, event.flags) {
                if type == .keyDown, !active, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    DispatchQueue.main.async { [weak self] in self?.moveFocusedWindow(to: index + 1) }
                }
                return nil
            }
        }
        // Cambiar ventanas (por defecto ⌘Tab); ⇧ retrocede y soltar el modificador elige.
        var switcher = WindowShortcuts.switcher
        let reverse = event.flags.contains(.maskShift)
        switcher.shift = reverse
        if type == .keyDown && switcher.matches(key, event.flags) {
            if !active {
                active = true; entries = []; selected = 0; steps = reverse ? -1 : 1; releasedEarly = false
                DispatchQueue.main.async { [weak self] in self?.begin() }
            } else {
                steps += reverse ? -1 : 1
                if !entries.isEmpty { selected = wrap(base + steps); render() }
            }
            return nil
        }
        if active && type == .keyDown && key == 53 { cancel(); return nil }
        if type == .flagsChanged && active && !switcher.held(event.flags) {
            if entries.isEmpty { releasedEarly = true } else { commit() }
        }
        return Unmanaged.passUnretained(event)
    }
    func wrap(_ s: Int) -> Int { ((s % entries.count) + entries.count) % entries.count }
    func begin() {
        guard active else { return }
        generation += 1
        let gen = generation
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.sorted { a,b in
            let order = (a.localizedName ?? "").localizedStandardCompare(b.localizedName ?? "")
            return order == .orderedSame ? a.processIdentifier < b.processIdentifier : order == .orderedAscending
        }
        axQueue.async { [weak self] in
            var groups: [(app: NSRunningApplication, windows: [(window: AXUIElement, title: String)])] = []
            var focusedFront: CFTypeRef?
            for app in apps {
                let ax = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(ax, 0.15)
                guard let windows = attribute(ax, kAXWindowsAttribute) as? [AXUIElement] else { continue }
                if app.processIdentifier == front { focusedFront = attribute(ax, kAXFocusedWindowAttribute) }
                var list: [(window: AXUIElement, title: String)] = []
                for window in windows {
                    guard attribute(window, kAXRoleAttribute) as? String == kAXWindowRole else { continue }
                    list.append((window, attribute(window, kAXTitleAttribute) as? String ?? ""))
                }
                groups.append((app, list))
            }
            DispatchQueue.main.async { self?.finish(gen, groups, focusedFront) }
        }
    }
    func finish(_ gen: Int, _ groups: [(app: NSRunningApplication, windows: [(window: AXUIElement, title: String)])], _ focusedFront: CFTypeRef?) {
        guard active, gen == generation else { return }
        var current: [AXUIElement] = []
        for group in groups {
            var found: [(rank: Int, entry: Entry)] = []
            for (window, title) in group.windows {
                current.append(window)
                if !seen.contains(where: { CFEqual($0, window) }) { seen.append(window) }
                let rank = seen.firstIndex(where: { CFEqual($0, window) }) ?? Int.max
                found.append((rank, Entry(app: group.app, window: window, title: title.isEmpty ? (group.app.localizedName ?? "Untitled") : title)))
            }
            entries += found.sorted { $0.rank < $1.rank }.map { $0.entry }
        }
        seen = seen.filter { w in current.contains(where: { CFEqual($0, w) }) }
        recent = recent.filter { w in current.contains(where: { CFEqual($0, w) }) }
        guard !entries.isEmpty else { cancel(); return }
        var focusedIndex: Int?
        if let focused = focusedFront, let i = entries.firstIndex(where: { CFEqual($0.window, focused) }) { focusedIndex = i; touch(entries[i].window) }
        if let i = focusedIndex { base = i } else { base = steps > 0 ? -1 : 0 }
        // El primer Tab va a la ventana anterior; los siguientes avanzan en orden alfabético desde ahí.
        if rememberLast && steps > 0, recent.count > 1, let i = entries.firstIndex(where: { CFEqual($0.window, recent[1]) }) { base = i - 1 }
        selected = wrap(base + steps)
        if releasedEarly { commit() } else { render() }
    }
    func render() {
        guard active, !entries.isEmpty else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen = screen else { return }
        let columns = max(1, min(8, Int((screen.visibleFrame.width - 40) / 156)))
        let start = (selected / columns) * columns
        let visible = Array(entries[start..<min(start + columns, entries.count)])
        let width = CGFloat(visible.count * 156 + 24), height: CGFloat = 178
        if panel == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; p.ignoresMouseEvents = true
            panel = p
        }
        let root = NSVisualEffectView(frame: NSRect(x: 0,y: 0,width: width,height: height))
        root.material = .hudWindow; root.blendingMode = .behindWindow; root.state = .active
        root.wantsLayer = true; root.layer?.cornerRadius = 15; root.layer?.masksToBounds = true
        for (i, entry) in visible.enumerated() {
            let tile = NSView(frame: NSRect(x: 12 + i*156,y: 14,width: 152,height: 152)); tile.wantsLayer = true
            if start+i == selected { tile.layer?.backgroundColor = NSColor.selectedContentBackgroundColor.cgColor; tile.layer?.cornerRadius = 10 }
            let icon = NSImageView(frame: NSRect(x: 28,y: 50,width: 96,height: 96)); icon.image = entry.app.icon; icon.imageScaling = .scaleProportionallyUpOrDown; tile.addSubview(icon)
            let label = NSTextField(labelWithString: entry.title); label.frame = NSRect(x: 4,y: 24,width: 144,height: 24); label.alignment = .center; label.lineBreakMode = .byTruncatingTail; label.font = .systemFont(ofSize: 12); label.textColor = .white; tile.addSubview(label)
            let appLabel = NSTextField(labelWithString: entry.app.localizedName ?? ""); appLabel.frame = NSRect(x: 4,y: 6,width: 144,height: 16); appLabel.alignment = .center; appLabel.font = .systemFont(ofSize: 10); appLabel.textColor = .white; tile.addSubview(appLabel)
            root.addSubview(tile)
        }
        panel?.contentView = root
        panel?.setFrame(NSRect(x: screen.visibleFrame.midX-width/2,y: screen.visibleFrame.midY-height/2,width: width,height: height), display: true)
        panel?.orderFrontRegardless()
    }
    func cancel() { active = false; panel?.orderOut(nil); entries = [] }
    func commit() {
        guard active, entries.indices.contains(selected) else { cancel(); return }
        let entry = entries[selected]; cancel()
        touch(entry.window)
        axQueue.async {
            let ax = AXUIElementCreateApplication(entry.app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.5)
            if attribute(entry.window, kAXMinimizedAttribute) as? Bool == true { AXUIElementSetAttributeValue(entry.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            AXUIElementSetAttributeValue(entry.window, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(ax, kAXFocusedWindowAttribute as CFString, entry.window)
            AXUIElementPerformAction(entry.window, kAXRaiseAction as CFString)
            DispatchQueue.main.async { entry.app.activate(options: []) }
        }
    }
}
// Activa "Switch to Desktop 1…5" con los modificadores de Go to Desktop (por defecto Control+N) si no está ya así, y lo aplica sin cerrar sesión.
func setupDesktopShortcuts(_ modifiers: Int) {
    let current = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
    let pending = (1...5).filter { n in
        guard let item = current[String(117 + n)] as? [String: Any], (item["enabled"] as? NSNumber)?.boolValue == true,
              let params = (item["value"] as? [String: Any])?["parameters"] as? [Int] else { return true }
        return params != [48 + n, Int(digitKeys[n - 1]), modifiers]
    }
    guard !pending.isEmpty else { return }
    var arguments = ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys", "-dict-add"]
    for n in pending {
        arguments += [String(117 + n), "<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>\(48 + n)</integer><integer>\(digitKeys[n - 1])</integer><integer>\(modifiers)</integer></array><key>type</key><string>standard</string></dict></dict>"]
    }
    for (tool, args) in [("/usr/bin/defaults", arguments), ("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])] {
        let process = Process(); process.executableURL = URL(fileURLWithPath: tool); process.arguments = args
        try? process.run(); process.waitUntilExit()
    }
}
// keep = true apaga el reordenamiento automático de escritorios de macOS; false lo vuelve a encender. Solo reinicia el Dock si cambia algo.
func applySpaceOrder(keep: Bool) {
    let current = UserDefaults(suiteName: "com.apple.dock")?.object(forKey: "mru-spaces") as? Bool ?? true
    guard current == keep else { return }
    for (tool, args) in [("/usr/bin/defaults", ["write", "com.apple.dock", "mru-spaces", "-bool", keep ? "false" : "true"]), ("/usr/bin/killall", ["Dock"])] {
        let process = Process(); process.executableURL = URL(fileURLWithPath: tool); process.arguments = args
        try? process.run(); process.waitUntilExit()
    }
    sleep(2) // el Dock tarda en volver; Mission Control y los cambios de escritorio dependen de él
}
let application = NSApplication.shared
let delegate = Switcher()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
