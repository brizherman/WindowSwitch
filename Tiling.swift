import AppKit
import ApplicationServices

// Función interna de macOS, solo de lectura: número de ventana (CGWindowID) de una ventana de Accessibility.
@_silgen_name("_AXUIElementGetWindow") func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

// Acomodo automático estilo Omarchy: la primera ventana a la izquierda, las demás apiladas a la derecha,
// todo con margen. Sin polling: solo reacciona a avisos de macOS (ventana creada/cerrada/minimizada, cambio de escritorio).
final class Tiler {
    static let shared = Tiler()
    static let margins = [0, 5, 10]
    // Se lee al reacomodar, así que un cambio en el menú se aplica al instante.
    static var gap: CGFloat { CGFloat(UserDefaults.standard.object(forKey: "tileMargin") as? Int ?? 10) }
    var enabled: Bool { UserDefaults.standard.object(forKey: "tileWindows") as? Bool ?? true }

    // Solo en main.
    private var running = false
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var work: DispatchWorkItem?
    // Solo en queue.
    private let queue = DispatchQueue(label: "local.windowswitch.tile", qos: .userInitiated)
    private var observers: [pid_t: AXObserver] = [:]
    private var watched: Set<CGWindowID> = []
    private var order: [CGWindowID] = []

    func start() {
        guard enabled, !running, AXIsProcessTrusted() else { return }
        running = true
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            tokens.append((ws, ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.schedule() }))
        }
        let nc = NotificationCenter.default
        tokens.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.schedule() }))
        schedule(0)
    }

    func stop() {
        guard running else { return }
        running = false
        work?.cancel(); work = nil
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        queue.async {
            for observer in self.observers.values { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
            self.observers = [:]; self.watched = []; self.order = []
        }
    }

    // Agrupa avisos seguidos en un solo reacomodo.
    func schedule(_ delay: Double = 0.2) {
        guard running else { return }
        work?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.dispatchRetile() }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // Algunas apps muestran la ventana nueva un poco después de crearla: un segundo intento.
    func scheduleLate() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.schedule(0) }
    }

    private func dispatchRetile() {
        guard running, let primary = NSScreen.screens.first else { return }
        // Accessibility mide desde la esquina superior izquierda de la pantalla principal.
        let top = primary.frame.height
        let screens = NSScreen.screens.map { s -> CGRect in
            let v = s.visibleFrame
            return CGRect(x: v.minX, y: top - v.maxY, width: v.width, height: v.height)
        }
        let me = getpid()
        let pids = Set(NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != me }
            .map { $0.processIdentifier })
        queue.async { self.retile(screens, pids) }
    }

    private func retile(_ screens: [CGRect], _ pids: Set<pid_t>) {
        for pid in observers.keys where !pids.contains(pid) {
            if let observer = observers.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
        // Ventanas visibles en el escritorio actual, de la de enfrente a la de atrás.
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return }
        let onScreen = info.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }.compactMap { ($0[kCGWindowNumber as String] as? Int).map { CGWindowID($0) } }
        let existing = Set(all.compactMap { ($0[kCGWindowNumber as String] as? Int).map { CGWindowID($0) } })

        var candidates: [CGWindowID: AXUIElement] = [:]
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            observe(pid, app)
            guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for window in windows {
                var id: CGWindowID = 0
                guard _AXUIElementGetWindow(window, &id) == .success, id != 0 else { continue }
                watch(pid, window, id)
                if tileable(window) { candidates[id] = window }
            }
        }
        watched = watched.filter { existing.contains($0) }
        // Las que siguen abiertas en otros escritorios conservan su lugar; las nuevas van al final (a la derecha).
        order = order.filter { existing.contains($0) }
        for id in onScreen where candidates[id] != nil && !order.contains(id) { order.append(id) }
        let visible = Set(onScreen)
        let tiled = order.filter { visible.contains($0) && candidates[$0] != nil }

        var byScreen: [Int: [AXUIElement]] = [:]
        for id in tiled {
            guard let window = candidates[id] else { continue }
            let frame = frameOf(window) ?? .zero
            let index = screens.firstIndex { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? 0
            byScreen[index, default: []].append(window)
        }
        for (index, windows) in byScreen where screens.indices.contains(index) {
            for (window, rect) in zip(windows, layout(windows.count, in: screens[index])) { place(window, rect) }
        }
    }

    private func layout(_ count: Int, in area: CGRect) -> [CGRect] {
        let g = Tiler.gap, r = area.insetBy(dx: g, dy: g)
        if count == 1 { return [r] }
        // Dos columnas: la izquierda con la mitad (redondeada hacia abajo) y la derecha con el resto.
        // 2 → 1+1, 3 → 1+2, 4 → 2+2, 5 → 2+3…
        let left = ((r.width - g) / 2).rounded()
        func column(_ n: Int, x: CGFloat, width: CGFloat) -> [CGRect] {
            let h = ((r.height - g * CGFloat(n - 1)) / CGFloat(n)).rounded(.down)
            return (0..<n).map { CGRect(x: x, y: r.minY + CGFloat($0) * (h + g), width: width, height: h) }
        }
        let leftCount = count / 2
        return column(leftCount, x: r.minX, width: left) + column(count - leftCount, x: r.minX + left + g, width: r.width - left - g)
    }

    // Solo ventanas normales que se pueden redimensionar: nada de diálogos, pantalla completa ni minimizadas.
    private func tileable(_ window: AXUIElement) -> Bool {
        guard attribute(window, kAXRoleAttribute) as? String == kAXWindowRole,
              attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              attribute(window, "AXFullScreen") as? Bool != true,
              attribute(window, kAXMinimizedAttribute) as? Bool != true,
              attribute(window, kAXModalAttribute) as? Bool != true else { return false }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &settable) == .success && settable.boolValue
    }

    private func place(_ window: AXUIElement, _ rect: CGRect) {
        if let now = frameOf(window), abs(now.minX - rect.minX) < 1, abs(now.minY - rect.minY) < 1,
           abs(now.width - rect.width) < 1, abs(now.height - rect.height) < 1 { return }
        var point = rect.origin, size = rect.size
        // Posición, tamaño y otra vez posición: si la ventana estaba cerca del borde, el tamaño puede moverla.
        if let p = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
        if let s = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s) }
        if let p = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p) }
    }

    private func observe(_ pid: pid_t, _ app: AXUIElement) {
        guard observers[pid] == nil else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, tileCallback, &observer) == .success, let observer = observer else { return }
        AXObserverAddNotification(observer, app, kAXWindowCreatedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
    }

    private func watch(_ pid: pid_t, _ window: AXUIElement, _ id: CGWindowID) {
        guard !watched.contains(id), let observer = observers[pid] else { return }
        for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            AXObserverAddNotification(observer, window, name as CFString, nil)
        }
        watched.insert(id)
    }
}

// Llega en el hilo principal (la fuente está en su run loop).
private let tileCallback: AXObserverCallback = { _, _, notification, _ in
    Tiler.shared.schedule()
    if (notification as String) == kAXWindowCreatedNotification { Tiler.shared.scheduleLate() }
}
