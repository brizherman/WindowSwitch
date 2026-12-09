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
    // Tamaño mínimo que cada ventana mostró (no se deja hacer más chica). Se aprende al acomodar.
    private var minSizes: [CGWindowID: CGSize] = [:]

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
            self.observers = [:]; self.watched = []; self.order = []; self.minSizes = [:]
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
        // Con el Dock en ocultar automático se usa toda la pantalla menos la barra de menú: macOS a veces sigue
        // reservando el espacio del Dock (por ejemplo después de Mission Control) aunque esté oculto.
        let dockHides = UserDefaults(suiteName: "com.apple.dock")?.bool(forKey: "autohide") ?? false
        let screens = NSScreen.screens.map { s -> CGRect in
            let v = s.visibleFrame, f = s.frame
            let area = dockHides ? CGRect(x: f.minX, y: f.minY, width: f.width, height: v.maxY - f.minY) : v
            return CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height)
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
        minSizes = minSizes.filter { existing.contains($0.key) }
        for id in onScreen where candidates[id] != nil && !order.contains(id) { order.append(id) }
        let visible = Set(onScreen)
        let tiled = order.filter { visible.contains($0) && candidates[$0] != nil }

        var byScreen: [Int: [(CGWindowID, AXUIElement)]] = [:]
        for id in tiled {
            guard let window = candidates[id] else { continue }
            let frame = frameOf(window) ?? .zero
            let index = screens.firstIndex { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? 0
            byScreen[index, default: []].append((id, window))
        }
        for (index, items) in byScreen where screens.indices.contains(index) {
            let area = screens[index]
            // Primer acomodo con los mínimos ya conocidos; si alguna ventana quedó más grande de lo pedido,
            // se guarda ese tamaño como su mínimo y se acomoda otra vez dándole el espacio que necesita.
            var learned = false
            for ((id, window), rect) in zip(items, layout(items.map { minSizes[$0.0] ?? .zero }, in: area)) {
                place(window, rect)
                guard let now = frameOf(window) else { continue }
                let old = minSizes[id] ?? .zero
                let w = now.width > rect.width + 1 ? max(old.width, now.width) : old.width
                let h = now.height > rect.height + 1 ? max(old.height, now.height) : old.height
                if w != old.width || h != old.height { minSizes[id] = CGSize(width: w, height: h); learned = true }
            }
            if learned {
                for ((_, window), rect) in zip(items, layout(items.map { minSizes[$0.0] ?? .zero }, in: area)) { place(window, rect) }
            }
        }
    }

    // mins: tamaño mínimo conocido de cada ventana (cero si no se sabe), en el orden de acomodo.
    private func layout(_ mins: [CGSize], in area: CGRect) -> [CGRect] {
        let g = Tiler.gap, r = area.insetBy(dx: g, dy: g), count = mins.count
        if count == 1 { return [r] }
        // Dos columnas: la izquierda con la mitad (redondeada hacia abajo) y la derecha con el resto.
        // 2 → 1+1, 3 → 1+2, 4 → 2+2, 5 → 2+3…
        let leftCount = count / 2
        let leftMins = Array(mins[..<leftCount]), rightMins = Array(mins[leftCount...])
        let needLeft = leftMins.map(\.width).max() ?? 0, needRight = rightMins.map(\.width).max() ?? 0
        // Mitad y mitad, salvo que una columna necesite más ancho: entonces la otra se angosta.
        var left = ((r.width - g) / 2).rounded()
        if needRight > r.width - left - g { left = (r.width - g - needRight).rounded(.down) }
        if needLeft > left { left = needLeft }
        let rightWidth = max(r.width - left - g, needRight)
        // Si no caben las dos, la derecha se recorre hacia la izquierda para no salirse de la pantalla.
        let rightX = max(r.minX, min(r.minX + left + g, r.maxX - rightWidth))

        func column(_ ms: [CGSize], x: CGFloat, width: CGFloat) -> [CGRect] {
            let n = ms.count, available = r.height - g * CGFloat(n - 1)
            // Las ventanas con alto mínimo mayor que su parte reciben su mínimo; las demás se reparten el resto.
            var fixed = Set<Int>(), share = available / CGFloat(n)
            while true {
                let rest = available - fixed.reduce(0) { $0 + ms[$1].height }
                share = fixed.count < n ? max(rest / CGFloat(n - fixed.count), 50) : 0
                let more = (0..<n).filter { !fixed.contains($0) && ms[$0].height > share }
                if more.isEmpty { break }
                fixed.formUnion(more)
            }
            var y = r.minY
            return (0..<n).map { i in
                let h = fixed.contains(i) ? ms[i].height : share.rounded(.down)
                // Si ya no cabe hacia abajo, se sube lo necesario (se traslapa lo menos posible).
                let rect = CGRect(x: x, y: max(r.minY, min(y, r.maxY - h)), width: width, height: h)
                y += h + g
                return rect
            }
        }
        return column(leftMins, x: r.minX, width: left) + column(rightMins, x: rightX, width: rightWidth)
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
