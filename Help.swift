import AppKit

// Ventana de ayuda: estado del permiso en vivo, botón a Accessibility y la guía completa (instalar, permisos, atajos).
// Se abre sola al arrancar si falta el permiso; en ese caso se cierra sola cuando el permiso queda listo.
final class HelpWindow: NSObject, NSWindowDelegate {
    static let shared = HelpWindow()
    var window: NSWindow?
    let statusLabel = NSTextField(labelWithString: "")
    let settingsButton = NSButton(title: "Open Accessibility Settings", target: nil, action: nil)
    var textView: NSTextView?
    var timer: Timer?
    var openedAutomatically = false

    // WindowSwitch recibe el teclado: hay permiso y el event tap está activo.
    static var active: Bool { delegate.tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func show(auto: Bool = false) {
        if window == nil { build() }
        openedAutomatically = auto && (window?.isVisible != true || openedAutomatically)
        textView?.textStorage?.setAttributedString(guide())
        textView?.scrollToBeginningOfDocument(nil)
        refresh()
        // Revisa el permiso cada segundo solo mientras la ventana está abierta.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "WindowSwitch Help"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentMinSize = NSSize(width: 480, height: 320)

        statusLabel.font = .boldSystemFont(ofSize: 14)
        settingsButton.target = self
        settingsButton.action = #selector(openSettings)
        settingsButton.bezelStyle = .rounded
        let top = NSStackView(views: [statusLabel, NSView(), settingsButton])
        top.orientation = .horizontal
        top.alignment = .centerY

        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 4, height: 8)
        textView = tv

        let line = NSBox(); line.boxType = .separator
        let stack = NSStackView(views: [top, line, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor),
            line.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        w.contentView = container
        window = w
    }

    func refresh() {
        if !HelpWindow.active { delegate.enable(prompt: false) }
        if HelpWindow.active {
            statusLabel.stringValue = "✓ WindowSwitch is active — keyboard access allowed"
            statusLabel.textColor = .systemGreen
            if openedAutomatically { window?.close() }
        } else {
            statusLabel.stringValue = "✗ Keyboard access not allowed yet — see step 3"
            statusLabel.textColor = .systemRed
        }
    }

    @objc func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate(); timer = nil
        openedAutomatically = false
    }

    // MARK: Texto de la guía

    func guide() -> NSAttributedString {
        let s = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let note: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        func title(_ t: String) {
            if s.length > 0 { s.append(NSAttributedString(string: "\n", attributes: body)) }
            s.append(NSAttributedString(string: t + "\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: NSColor.labelColor]))
        }
        func text(_ t: String) { s.append(NSAttributedString(string: t + "\n", attributes: body)) }
        func small(_ t: String) { s.append(NSAttributedString(string: t + "\n", attributes: note)) }

        title("1. Install or update")
        text("1. If WindowSwitch is running, choose Quit WindowSwitch in the ⇥ menu.")
        text("2. Open WindowSwitch.dmg and drag WindowSwitch to Applications. If asked, choose Replace.")
        text("3. Open WindowSwitch from Applications.")
        small("You don't need to delete the old version first. Your shortcuts and desktops are kept.")

        title("2. If macOS won't open it")
        text("WindowSwitch isn't notarized by Apple, so the first time macOS may say it can't be opened:")
        text("1. Click Done (don't move it to the Trash).")
        text("2. Open System Settings → Privacy & Security and scroll down to Security.")
        text("3. Next to \"WindowSwitch was blocked…\", click Open Anyway, enter your password and click Open Anyway again.")
        small("Only needed once per Mac after installing or updating.")

        title("3. Allow keyboard access (Accessibility)")
        text("1. Click Open Accessibility Settings at the top of this window.")
        text("2. Turn on WindowSwitch and enter your password if asked.")
        text("3. The status at the top turns green ✓. No restart needed.")
        text("If WindowSwitch is already on but the status is still red (common after an update):")
        text("1. Select WindowSwitch in the list and click –.")
        text("2. Click +, choose Applications → WindowSwitch and turn it on.")
        text("Still red? Also check Privacy & Security → Input Monitoring, then Quit WindowSwitch and open it again.")
        small("You can always come back here: ⇥ menu → Help…")

        title("4. Start at login")
        text("Open at Login in the ⇥ menu (on by default).")

        title("5. Shortcuts")
        var back = WindowShortcuts.switcher; back.shift = true
        let move = WindowShortcuts.move.modifierText, desktop = WindowShortcuts.desktop.modifierText
        text("• Switch windows: \(WindowShortcuts.switcher.display) — keep holding and press Tab again; \(back.display) goes back; Esc cancels.")
        if delegate.moveEnabled { text("• Move window to desktop: \(move) + 1–5 — creates the desktop if missing.") }
        text("• Go to desktop: \(desktop) + 1–5.")
        text("• Retile now: \(WindowShortcuts.retile.display).")
        text("• Arrange desktops: \(WindowShortcuts.arrange.display) — opens closed apps on their desktops, moves every window to its desktop and returns to where you were. Esc stops.")
        let apps = AppShortcutStore.shared.items.compactMap { item in item.hotkey.map { "• \(item.name): \($0.display)" } }
        if !apps.isEmpty { text("Open apps:"); apps.forEach { text($0) } }
        small("Change them in ⇥ menu → App Shortcuts…")

        title("6. Desktops")
        text("In ⇥ menu → App Shortcuts… → Desktops, choose one app per desktop (up to 5) and where other apps go.")
        text("• Set Up Desktops at Launch: when the Mac starts, creates the desktops and opens each app on its own.")
        text("• Arrange at Launch: also sorts the windows when the Mac starts.")
        text("• Keep Desktops in Order: keeps Desktop 2 as Desktop 2 (recommended).")
        return s
    }
}
