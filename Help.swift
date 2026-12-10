import AppKit

// Ventana de ayuda: estado del permiso en vivo, botón a Accessibility y la guía completa (instalar, permisos, atajos).
// Se abre sola al arrancar si falta el permiso; en ese caso se cierra sola cuando el permiso queda listo.
//
// Formato de los textos de la guía:
//   **texto**  → negrita
//   [texto]    → menú, ajuste o botón (etiqueta de color; "›" separa los pasos de un menú)
//   {texto}    → teclas (dibujadas como tecla)

// Tarjeta con esquinas redondeadas; los colores se resuelven con el modo claro u oscuro actual.
final class CardView: NSView {
    var fill: NSColor = .controlBackgroundColor { didSet { needsDisplay = true } }
    var border: NSColor? = .separatorColor { didSet { needsDisplay = true } }
    var radius: CGFloat = 12
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; translatesAutoresizingMaskIntoConstraints = false }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = radius
        layer?.backgroundColor = fill.cgColor
        layer?.borderWidth = border == nil ? 0 : 1
        layer?.borderColor = border?.cgColor
    }
}

final class HelpWindow: NSObject, NSWindowDelegate {
    static let shared = HelpWindow()
    var window: NSWindow?
    var timer: Timer?
    var openedAutomatically = false
    var appearanceObservation: NSKeyValueObservation?
    var appearance = NSAppearance(named: .aqua)!

    // Medidas: ancho del contenido y de cada tarjeta por dentro.
    let width: CGFloat = 600
    let pad: CGFloat = 20
    var inner: CGFloat { width - pad * 2 }

    // Tarjeta de estado (se reutiliza entre reconstrucciones).
    let statusCard = CardView()
    let statusIcon = NSImageView()
    let statusTitle = NSTextField(labelWithString: "")
    let statusDetail = NSTextField(labelWithString: "")
    let settingsButton = NSButton(title: "Open Accessibility Settings", target: nil, action: nil)

    // WindowSwitch recibe el teclado: hay permiso y el event tap está activo.
    static var active: Bool { delegate.tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func show(auto: Bool = false) {
        let wasVisible = window?.isVisible == true
        openedAutomatically = auto && (!wasVisible || openedAutomatically)
        if window == nil { makeWindow() }
        rebuild(resize: !wasVisible)
        refresh()
        // Revisa el permiso cada segundo solo mientras la ventana está abierta.
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        NSApp.activate(ignoringOtherApps: true)
        if !wasVisible { window?.center() }
        window?.makeKeyAndOrderFront(nil)
    }

    func makeWindow() {
        let full = width + 48
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: full, height: 720), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = "WindowSwitch Help"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentMinSize = NSSize(width: full, height: 360)
        w.contentMaxSize = NSSize(width: full, height: 10_000)
        window = w

        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 32).isActive = true
        statusIcon.symbolConfiguration = .init(pointSize: 26, weight: .semibold)
        statusTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        statusDetail.font = .systemFont(ofSize: 12)
        statusDetail.textColor = .secondaryLabelColor
        settingsButton.bezelStyle = .rounded
        settingsButton.controlSize = .large
        settingsButton.keyEquivalent = "\r"
        settingsButton.target = self
        settingsButton.action = #selector(openSettings)
        let texts = NSStackView(views: [statusTitle, statusDetail])
        texts.orientation = .vertical; texts.alignment = .leading; texts.spacing = 2
        let row = hstack([statusIcon, texts, spacer(), settingsButton], spacing: 12)
        row.alignment = .centerY
        statusCard.radius = 14
        statusCard.widthAnchor.constraint(equalToConstant: width).isActive = true
        statusCard.addSubview(row)
        pin(row, in: statusCard, inset: 16)

        appearanceObservation = w.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { if self?.window?.isVisible == true { self?.rebuild(resize: false) } }
        }
    }

    func refresh() {
        if !HelpWindow.active { delegate.enable(prompt: false) }
        let ok = HelpWindow.active
        let color: NSColor = ok ? .systemGreen : .systemOrange
        statusIcon.image = NSImage(systemSymbolName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", accessibilityDescription: nil)
        statusIcon.contentTintColor = color
        statusTitle.stringValue = ok ? "WindowSwitch is ready" : "Keyboard access isn't allowed yet"
        statusDetail.stringValue = ok ? "Keyboard access is allowed. Nothing else to do." : "Click the button, then follow Step 3 below."
        settingsButton.isHidden = ok
        statusCard.fill = color.withAlphaComponent(0.12)
        statusCard.border = color.withAlphaComponent(0.35)
        if ok && openedAutomatically { window?.close() }
    }

    @objc func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate(); timer = nil
        openedAutomatically = false
    }

    // MARK: Contenido

    func rebuild(resize: Bool) {
        guard let window = window else { return }
        appearance = window.effectiveAppearance
        let previous = (window.contentView as? NSScrollView)?.contentView.bounds.origin

        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header())
        statusCard.removeFromSuperview()
        stack.addArrangedSubview(statusCard)
        stack.setCustomSpacing(26, after: statusCard)
        for card in sections() { stack.addArrangedSubview(card) }
        let footer = text("Open this guide anytime from [⇥ menu › Help…]", size: 12, color: .secondaryLabelColor, width: width)
        footer.alignment = .center
        stack.addArrangedSubview(footer)

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -28)])
        let fit = doc.fittingSize

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)])
        window.contentView = scroll
        if resize {
            let screen = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
            window.setContentSize(NSSize(width: width + 48, height: min(fit.height, screen - 80)))
        }
        if let previous = previous {
            scroll.layoutSubtreeIfNeeded()
            scroll.contentView.scroll(to: previous)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func header() -> NSView {
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 56).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 56).isActive = true
        let title = NSTextField(labelWithString: "WindowSwitch Help")
        title.font = .systemFont(ofSize: 24, weight: .bold)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let subtitle = NSTextField(labelWithString: "Version \(version) · Install, permissions and shortcuts")
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        let texts = NSStackView(views: [title, subtitle])
        texts.orientation = .vertical; texts.alignment = .leading; texts.spacing = 2
        let row = hstack([icon, texts], spacing: 14)
        row.alignment = .centerY
        return row
    }

    enum Item {
        case step(String)               // paso numerado (la numeración vuelve a 1 después de cada subtítulo)
        case bullet(String, String)     // símbolo + texto
        case note(String)               // nota gris con ícono de información
        case subhead(String, String, NSColor) // símbolo, título, color
        case shortcut(String, String, String) // acción, explicación, teclas
        case desktop(Int, DesktopApp)
    }

    func sections() -> [NSView] {
        var cards: [NSView] = []
        cards.append(card("STEP 1", "arrow.down.app.fill", "Install or Update", [
            .step("Quit the copy that's running: [⇥ menu › Quit WindowSwitch]"),
            .step("Open **WindowSwitch.dmg** and drag WindowSwitch onto the [Applications] folder."),
            .step("If macOS asks, click [Replace]."),
            .step("Open WindowSwitch from [Applications]."),
            .note("You don't need to delete the old version first. Your shortcuts and desktops are kept.")]))
        cards.append(card("STEP 2", "lock.shield.fill", "If macOS Won't Open It", [
            .note("WindowSwitch isn't notarized by Apple, so macOS blocks it the first time you open it."),
            .step("In the warning, click [Done]. Don't choose Move to Trash."),
            .step("Open [System Settings › Privacy & Security]."),
            .step("Scroll down to **Security**. Next to “WindowSwitch was blocked”, click [Open Anyway]."),
            .step("Enter your password and click [Open Anyway] again."),
            .note("Needed once after each install or update.")]))
        cards.append(card("STEP 3", "keyboard.fill", "Allow Keyboard Access", [
            .step("Click [Open Accessibility Settings] at the top of this window."),
            .step("Turn on **WindowSwitch** and enter your password."),
            .step("The box at the top turns green. No restart needed."),
            .subhead("exclamationmark.triangle.fill", "Already on but still not working? (common after an update)", .systemOrange),
            .step("Select **WindowSwitch** in the list and click {–}."),
            .step("Click {+}, choose [Applications › WindowSwitch] and turn it on."),
            .step("Still not working? Check [Privacy & Security › Input Monitoring] too, then [⇥ menu › Quit WindowSwitch] and open it again.")]))
        cards.append(card("STEP 4", "power.circle.fill", "Start at Login", [
            .bullet("checkmark.circle.fill", "Keep [⇥ menu › Open at Login] checked so WindowSwitch is always running. It's on by default.")]))

        var keys: [Item] = []
        keys.append(.shortcut("Switch windows", "Keep holding and press Tab to move. Add ⇧ to go back, Esc cancels.", WindowShortcuts.switcher.display))
        if delegate.moveEnabled {
            keys.append(.shortcut("Move window to desktop", "Sends the front window to desktop 1–5. Creates it if missing.", WindowShortcuts.move.modifierText + " + 1–5"))
        }
        keys.append(.shortcut("Go to desktop", "Jumps to desktop 1–5.", WindowShortcuts.desktop.modifierText + " + 1–5"))
        keys.append(.shortcut("Retile now", "Re-tiles the windows of this desktop.", WindowShortcuts.retile.display))
        keys.append(.shortcut("Arrange desktops", "Opens closed apps on their desktops, sorts every window and brings you back. Esc stops.", WindowShortcuts.arrange.display))
        let apps = AppShortcutStore.shared.items.filter { $0.hotkey != nil }
        if !apps.isEmpty {
            keys.append(.subhead("square.grid.2x2.fill", "Open Apps", .controlAccentColor))
            for item in apps {
                keys.append(.shortcut(item.name, item.newWindow ? "Opens a new window." : "Opens it or brings it to the front.", item.hotkey!.display))
            }
        }
        keys.append(.note("Change any shortcut in [⇥ menu › App Shortcuts…]"))
        cards.append(card("REFERENCE", "command.square.fill", "Your Shortcuts", keys))

        var desks: [Item] = DesktopStore.shared.items.prefix(DesktopStore.maxDesktops).enumerated().map { .desktop($0.offset + 1, $0.element) }
        desks += [
            .note("Change them in [⇥ menu › App Shortcuts…] under **Desktops**."),
            .bullet("checkmark.circle.fill", "[Set Up Desktops at Launch] creates the desktops and opens each app when the Mac starts."),
            .bullet("checkmark.circle.fill", "[Arrange at Launch] also sorts the windows when the Mac starts."),
            .bullet("checkmark.circle.fill", "[Keep Desktops in Order] keeps Desktop 2 as Desktop 2. Recommended."),
            .bullet("arrow.triangle.2.circlepath", "Messed up? Press {\(WindowShortcuts.arrange.display)} to put everything back.")]
        cards.append(card("REFERENCE", "rectangle.split.3x1.fill", "Your Desktops", desks))
        return cards
    }

    // MARK: Piezas

    func card(_ eyebrow: String, _ symbol: String, _ title: String, _ items: [Item]) -> NSView {
        let c = CardView()
        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        let icon = symbolView(symbol, size: 18, color: .controlAccentColor)
        let eyebrowLabel = NSTextField(labelWithString: eyebrow)
        eyebrowLabel.font = .systemFont(ofSize: 10, weight: .bold)
        eyebrowLabel.textColor = .controlAccentColor
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        let titles = NSStackView(views: [eyebrowLabel, titleLabel])
        titles.orientation = .vertical; titles.alignment = .leading; titles.spacing = 1
        let head = hstack([icon, titles], spacing: 10)
        head.alignment = .centerY
        stack.addArrangedSubview(head)
        stack.setCustomSpacing(16, after: head)

        var number = 0
        var lastShortcut: NSView?
        for item in items {
            var view: NSView
            switch item {
            case .step(let s):
                number += 1
                view = hstack([badge(number), text(s, width: inner - 34)], spacing: 12)
                (view as! NSStackView).alignment = .top
            case .bullet(let symbol, let s):
                let icon = symbolView(symbol, size: 14, color: .controlAccentColor)
                view = hstack([icon, text(s, width: inner - 28)], spacing: 10)
                (view as! NSStackView).alignment = .top
            case .note(let s):
                let icon = symbolView("info.circle", size: 13, color: .secondaryLabelColor)
                view = hstack([icon, text(s, size: 12, color: .secondaryLabelColor, width: inner - 26)], spacing: 8)
                (view as! NSStackView).alignment = .top
            case .subhead(let symbol, let s, let color):
                number = 0
                let icon = symbolView(symbol, size: 14, color: color)
                let label = NSTextField(labelWithString: s)
                label.font = .systemFont(ofSize: 13, weight: .semibold)
                view = hstack([icon, label], spacing: 8)
                (view as! NSStackView).alignment = .centerY
                if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(20, after: last) }
            case .shortcut(let action, let detail, let keys):
                if lastShortcut != nil { let line = NSBox(); line.boxType = .separator; stack.addArrangedSubview(line); line.widthAnchor.constraint(equalToConstant: inner).isActive = true }
                let name = NSTextField(labelWithString: action)
                name.font = .systemFont(ofSize: 13, weight: .semibold)
                let info = text(detail, size: 12, color: .secondaryLabelColor, width: inner - 220)
                let texts = NSStackView(views: [name, info])
                texts.orientation = .vertical; texts.alignment = .leading; texts.spacing = 2
                view = hstack([texts, spacer(), text("{\(keys)}", width: nil)], spacing: 12)
                (view as! NSStackView).alignment = .centerY
                lastShortcut = view
            case .desktop(let n, let app):
                let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: app.url.path))
                icon.translatesAutoresizingMaskIntoConstraints = false
                icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
                let name = NSTextField(labelWithString: app.name + (app.command.isEmpty || !app.acceptsCommand ? "" : "  ·  runs \(app.command)"))
                name.font = .systemFont(ofSize: 13)
                view = hstack([badge(n), icon, name], spacing: 10)
                (view as! NSStackView).alignment = .centerY
            }
            if case .note = item, lastShortcut != nil, let last = stack.arrangedSubviews.last { stack.setCustomSpacing(18, after: last) }
            stack.addArrangedSubview(view)
            if case .desktop(let n, _) = item, n == min(DesktopStore.shared.items.count, DesktopStore.maxDesktops) { stack.setCustomSpacing(18, after: view) }
        }
        c.addSubview(stack)
        pin(stack, in: c, inset: pad)
        c.widthAnchor.constraint(equalToConstant: width).isActive = true
        return c
    }

    func badge(_ n: Int) -> NSView {
        let b = CardView()
        b.fill = .controlAccentColor; b.border = nil; b.radius = 11
        let label = NSTextField(labelWithString: "\(n)")
        label.font = .systemFont(ofSize: 12, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        b.addSubview(label)
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: 22), b.heightAnchor.constraint(equalToConstant: 22),
            label.centerXAnchor.constraint(equalTo: b.centerXAnchor), label.centerYAnchor.constraint(equalTo: b.centerYAnchor)])
        return b
    }

    func symbolView(_ name: String, size: CGFloat, color: NSColor) -> NSImageView {
        let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage())
        v.symbolConfiguration = .init(pointSize: size, weight: .semibold)
        v.contentTintColor = color
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }

    func spacer() -> NSView {
        let v = NSView()
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return v
    }

    func hstack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal; s.spacing = spacing
        return s
    }

    func pin(_ view: NSView, in container: NSView, inset: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: inset),
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: inset),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -inset),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -inset)])
    }

    // Texto con formato que salta de línea dentro del ancho dado (nil = una sola línea).
    func text(_ s: String, size: CGFloat = 13, color: NSColor = .labelColor, width: CGFloat?) -> NSTextField {
        let l = NSTextField(labelWithAttributedString: rich(s, size: size, color: color))
        if let width = width {
            l.lineBreakMode = .byWordWrapping
            l.maximumNumberOfLines = 0
            l.preferredMaxLayoutWidth = width
            l.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        l.setContentCompressionResistancePriority(.required, for: .vertical)
        return l
    }

    func rich(_ text: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: size)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 5
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let out = NSMutableAttributedString()
        let ns = text as NSString
        let regex = try! NSRegularExpression(pattern: #"\*\*(.+?)\*\*|\[(.+?)\]|\{(.+?)\}"#)
        var last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out.append(NSAttributedString(string: ns.substring(with: NSRange(location: last, length: m.range.location - last)), attributes: base))
            if m.range(at: 1).location != NSNotFound {
                var bold = base; bold[.font] = NSFont.systemFont(ofSize: size, weight: .semibold)
                out.append(NSAttributedString(string: ns.substring(with: m.range(at: 1)), attributes: bold))
            } else if m.range(at: 2).location != NSNotFound {
                out.append(chip(ns.substring(with: m.range(at: 2)), key: false, base: base, font: font))
            } else {
                out.append(chip(ns.substring(with: m.range(at: 3)), key: true, base: base, font: font))
            }
            last = m.range.location + m.range.length
        }
        out.append(NSAttributedString(string: ns.substring(from: last), attributes: base))
        return out
    }

    // Etiqueta redondeada dentro del texto: menús en color de acento, teclas como tecla con borde.
    func chip(_ label: String, key: Bool, base: [NSAttributedString.Key: Any], font: NSFont) -> NSAttributedString {
        let chipFont = NSFont.systemFont(ofSize: font.pointSize - 1, weight: key ? .medium : .semibold)
        let appearance = self.appearance
        var textColor = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance { textColor = (key ? NSColor.labelColor : NSColor.controlAccentColor).usingColorSpace(.deviceRGB) ?? .labelColor }
        let attrs: [NSAttributedString.Key: Any] = [.font: chipFont, .foregroundColor: textColor]
        let size = (label as NSString).size(withAttributes: attrs)
        let padX: CGFloat = key ? 8 : 7
        let w = ceil(size.width) + padX * 2, h = ceil(size.height) + (key ? 6 : 4)
        let image = NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                if key {
                    let body = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
                    NSColor.controlBackgroundColor.setFill(); body.fill()
                    NSColor.tertiaryLabelColor.setStroke(); body.lineWidth = 1; body.stroke()
                    // Sombra inferior de tecla.
                    let bottom = NSBezierPath(roundedRect: NSRect(x: 1, y: 0.5, width: rect.width - 2, height: 2), xRadius: 1, yRadius: 1)
                    NSColor.tertiaryLabelColor.setFill(); bottom.fill()
                } else {
                    let body = NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5)
                    NSColor.controlAccentColor.withAlphaComponent(0.15).setFill(); body.fill()
                }
                (label as NSString).draw(at: NSPoint(x: padX, y: (h - size.height) / 2 + (key ? 1 : 0)), withAttributes: attrs)
            }
            return true
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: round((font.capHeight - h) / 2), width: w, height: h)
        let s = NSMutableAttributedString(attachment: attachment)
        s.addAttributes(base, range: NSRange(location: 0, length: s.length))
        return s
    }
}
