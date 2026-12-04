import AppKit
import ApplicationServices
import ServiceManagement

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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.enable(prompt: false) }
        }
        enable(prompt: true)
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
        if tap == nil, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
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
        guard let tap = tap else {
            if !prompt { return }
            let alert = NSAlert(); alert.messageText = "Keyboard access unavailable"; alert.informativeText = "Check Privacy & Security > Accessibility and Input Monitoring, then choose Grant Accessibility Permission… in the ⇥ menu bar menu."; alert.runModal(); return
        }
        if let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }; cancel(); return Unmanaged.passUnretained(event)
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let command = event.flags.contains(.maskCommand)
        if type == .keyDown && key == 48 && command && !event.flags.contains(.maskControl) && !event.flags.contains(.maskAlternate) {
            let reverse = event.flags.contains(.maskShift)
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
        if type == .flagsChanged && active && !command {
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
let application = NSApplication.shared
let delegate = Switcher()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
