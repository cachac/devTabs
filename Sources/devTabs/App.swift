import AppKit
import ApplicationServices
import DevTabsCore
import ServiceManagement

enum Log {
    private static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/devTabs.log")

    static func write(_ message: String) {
        Journal.write(ActivityEvent(time: Date(), action: "log", source: .devTabs, detail: ["mensaje": message]))
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let wm = WindowManager()
    private var statusItem: NSStatusItem?
    private var trustTimer: Timer?
    private var loginItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        WindowManager.shared = wm
        buildMenu()
        if AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
            begin()
            return
        }
        Log.write("esperando el permiso de Accesibilidad")
        trustTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard AXIsProcessTrusted() else { return }
            timer.invalidate()
            self?.begin()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        wm.stop()
        Log.write("devTabs cerrado")
        Journal.flush()
    }

    private func begin() {
        Keys.register(wm)
        wm.start()
    }

    private func buildMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = Self.menuBarIcon()
        let menu = NSMenu()
        menu.addItem(withTitle: "Prender o apagar el tiling en este workspace", action: #selector(toggleTiling), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reacomodar", action: #selector(reload), keyEquivalent: "").target = self
        let gaps = NSMenu()
        for value in [0, 2, 4, 8, 12, 16, 24] {
            let option = gaps.addItem(withTitle: "\(value) px", action: #selector(chooseGap(_:)), keyEquivalent: "")
            option.target = self
            option.tag = value
            option.state = CGFloat(value) == wm.config.gap ? .on : .off
        }
        menu.addItem(withTitle: "Separación entre ventanas", action: nil, keyEquivalent: "").submenu = gaps
        menu.addItem(withTitle: "Atajos", action: nil, keyEquivalent: "").submenu = shortcutsMenu()
        menu.addItem(.separator())
        let login = menu.addItem(withTitle: "Abrir al iniciar sesión", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        loginItem = login
        let journal = menu.addItem(withTitle: "Registrar actividad", action: #selector(toggleJournal(_:)), keyEquivalent: "")
        journal.target = self
        journal.state = Journal.enabled ? .on : .off
        menu.delegate = self
        menu.addItem(withTitle: "Salir de devTabs", action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu
        statusItem = item
    }

    /// El acordeón de devTabs: la ventana del frente y dos franjas que asoman detrás.
    private static func menuBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(roundedRect: NSRect(x: 1, y: 1.5, width: 10.5, height: 15), xRadius: 2.75, yRadius: 2.75).fill()
            for (x, inset) in [(13.75, 1.5), (16.25, 3.0)] as [(CGFloat, CGFloat)] {
                let strip = NSBezierPath()
                strip.move(to: NSPoint(x: x, y: 2.25 + inset))
                strip.line(to: NSPoint(x: x, y: 15.75 - inset))
                strip.lineWidth = 1.5
                strip.lineCapStyle = .round
                strip.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "devTabs"
        return image
    }

    /// Lista de sólo lectura: elegir una fila no hace nada, sólo cierra el menú.
    private func shortcutsMenu() -> NSMenu {
        let list = NSMenu()
        list.autoenablesItems = false
        func header(_ text: String) {
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.attributedTitle = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
            item.isEnabled = false
            list.addItem(item)
        }
        func row(_ keys: String, _ action: String) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 170)]
            let text = "\(keys)\t\(action)"
            let item = NSMenuItem(title: text, action: #selector(readOnly), keyEquivalent: "")
            item.target = self
            item.attributedTitle = NSAttributedString(string: text, attributes: [.paragraphStyle: paragraph, .font: NSFont.menuFont(ofSize: 0)])
            list.addItem(item)
        }
        header("Control + Comando +")
        for entry in Keys.reference { row(entry.keys, entry.action) }
        list.addItem(.separator())
        header("Con el mouse")
        row("Clic en una pestaña", "Activarla")
        row("Arrastrar una pestaña", "Llevarla a otra posición")
        row("Arrastrar un borde", "Cambiar tamaños o la franja del acordeón")
        row("Soltar en otro monitor", "Acomodar la ventana ahí")
        return list
    }

    @objc private func readOnly() {}

    @objc private func chooseGap(_ sender: NSMenuItem) {
        wm.record("separación", .menu, detail: ["px": "\(sender.tag)"]) { wm.setGap(CGFloat(sender.tag)) }
        sender.menu?.items.forEach { $0.state = $0 === sender ? .on : .off }
    }

    /// Agrega o saca devTabs de los ítems de inicio de sesión de macOS.
    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                Log.write("devTabs ya no se abre al iniciar sesión")
            } else {
                try service.register()
                Log.write("devTabs se abre al iniciar sesión")
            }
        } catch {
            Log.write("no pude cambiar el inicio de sesión: \(error.localizedDescription)")
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    /// Prende o apaga la bitácora. Las dos cosas quedan anotadas en ella, para que un hueco no parezca falta de uso.
    @objc private func toggleJournal(_ sender: NSMenuItem) {
        if Journal.enabled { wm.recordState("bitácora apagada", .menu) }
        Journal.enabled.toggle()
        if Journal.enabled { wm.recordState("bitácora prendida", .menu) }
        sender.state = Journal.enabled ? .on : .off
    }

    @objc private func toggleTiling() { wm.record("tiling", .menu) { wm.toggleTiling() } }
    @objc private func reload() { wm.record("reacomodar", .menu) { wm.rearrange() } }
    @objc private func quit() { NSApp.terminate(nil) }
}

extension AppDelegate: NSMenuDelegate {
    /// El ítem de inicio de sesión también se cambia desde Ajustes del Sistema: se relee al abrir el menú.
    func menuWillOpen(_ menu: NSMenu) {
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}
