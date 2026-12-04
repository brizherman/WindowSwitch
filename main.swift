import AppKit
import ApplicationServices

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
final class Switcher: NSObject, NSApplicationDelegate {
    var tap: CFMachPort?
    var panel: NSPanel?
    var entries: [Entry] = []
    var selected = 0
    var active = false
    var steps = 0
    var releasedEarly = false
    var status: NSStatusItem?
    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status?.button?.title = "⇥"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Enable / Retry Permissions", action: #selector(enable), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit WindowSwitch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.items.first?.target = self
        status?.menu = menu
        enable()
    }
    @objc func enable() {
        if tap != nil { return }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, context in
            guard let context = context else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<Switcher>.fromOpaque(context).takeUnretainedValue()
            return owner.handle(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap = tap else {
            let alert = NSAlert(); alert.messageText = "Keyboard access unavailable"; alert.informativeText = "Check Privacy & Security > Accessibility and Input Monitoring, then retry from the menu bar."; alert.runModal(); return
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
                if !entries.isEmpty { selected = wrap(steps); render() }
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
        let front = NSWorkspace.shared.frontmostApplication
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }.sorted { a,b in
            if a.processIdentifier == b.processIdentifier { return false }
            if a.processIdentifier == front?.processIdentifier { return true }
            if b.processIdentifier == front?.processIdentifier { return false }
            return (a.localizedName ?? "") < (b.localizedName ?? "")
        }
        for app in apps {
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.15)
            guard let windows = attribute(ax, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            let focused = attribute(ax, kAXFocusedWindowAttribute)
            let ordered = windows.sorted { a,b in
                guard let focused = focused else { return false }
                return CFEqual(a, focused) && !CFEqual(b, focused)
            }
            for window in ordered {
                let role = attribute(window, kAXRoleAttribute) as? String
                guard role == kAXWindowRole else { continue }
                let title = attribute(window, kAXTitleAttribute) as? String ?? ""
                entries.append(Entry(app: app, window: window, title: title.isEmpty ? (app.localizedName ?? "Untitled") : title))
            }
        }
        guard !entries.isEmpty else { cancel(); return }
        selected = wrap(steps)
        if releasedEarly { commit() } else { render() }
    }
    func render() {
        guard active, !entries.isEmpty else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen = screen else { return }
        let columns = max(1, min(8, Int((screen.visibleFrame.width - 40) / 132)))
        let start = (selected / columns) * columns
        let visible = Array(entries[start..<min(start + columns, entries.count)])
        let width = CGFloat(visible.count * 132 + 24), height: CGFloat = 130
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
            let tile = NSView(frame: NSRect(x: 12 + i*132,y: 14,width: 128,height: 104)); tile.wantsLayer = true
            if start+i == selected { tile.layer?.backgroundColor = NSColor.selectedContentBackgroundColor.cgColor; tile.layer?.cornerRadius = 10 }
            let icon = NSImageView(frame: NSRect(x: 40,y: 49,width: 48,height: 48)); icon.image = entry.app.icon; icon.imageScaling = .scaleProportionallyUpOrDown; tile.addSubview(icon)
            let label = NSTextField(labelWithString: entry.title); label.frame = NSRect(x: 4,y: 20,width: 120,height: 24); label.alignment = .center; label.lineBreakMode = .byTruncatingTail; label.font = .systemFont(ofSize: 12); label.textColor = .white; tile.addSubview(label)
            let appLabel = NSTextField(labelWithString: entry.app.localizedName ?? ""); appLabel.frame = NSRect(x: 4,y: 4,width: 120,height: 16); appLabel.alignment = .center; appLabel.font = .systemFont(ofSize: 10); appLabel.textColor = .white; tile.addSubview(appLabel)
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
        if attribute(entry.window, kAXMinimizedAttribute) as? Bool == true { AXUIElementSetAttributeValue(entry.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        AXUIElementSetAttributeValue(entry.window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(entry.app.processIdentifier), kAXFocusedWindowAttribute as CFString, entry.window)
        AXUIElementPerformAction(entry.window, kAXRaiseAction as CFString)
        entry.app.activate(options: [])
    }
}
let application = NSApplication.shared
let delegate = Switcher()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
