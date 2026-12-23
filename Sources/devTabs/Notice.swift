import AppKit

/// Un aviso breve en el centro de un monitor. No toma el foco ni los clics y se va solo.
enum Notice {
    private static var panel: NSPanel?
    private static var hide: DispatchWorkItem?

    /// `area` usa las coordenadas de AppKit.
    static func show(_ text: String, in area: CGRect) {
        close()
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 17, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.maximumNumberOfLines = 0
        label.preferredMaxLayoutWidth = min(560, area.width - 120)
        let text = label.fittingSize
        let size = NSSize(width: text.width + 48, height: text.height + 32)
        let background = NSView(frame: NSRect(origin: .zero, size: size))
        background.wantsLayer = true
        background.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.92).cgColor
        background.layer?.cornerRadius = 14
        label.frame = NSRect(x: 24, y: 16, width: text.width, height: text.height)
        background.addSubview(label)

        let panel = NSPanel(contentRect: NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                                                width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.contentView = background
        panel.orderFrontRegardless()
        self.panel = panel
        let work = DispatchWorkItem { close() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    static func close() {
        hide?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}
