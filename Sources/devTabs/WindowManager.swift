import AppKit
import ApplicationServices
import DevTabsCore
import Security

private func axObserverCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    WindowManager.shared?.handle(notification as String, element: element)
}

/// Un árbol por Space de cada monitor. Sólo toca las ventanas del Space visible y nunca las saca de la pantalla.
final class WindowManager {
    static var shared: WindowManager?

    /// La separación entre ventanas y la franja del accordion se guardan en las preferencias de la app (`dev.devtabs`).
    private(set) var config: Config = {
        let defaults = UserDefaults.standard
        var config = Config(gap: 8, barHeight: 28, accordionPadding: 30)
        if defaults.object(forKey: "gap") != nil { config.gap = CGFloat(defaults.double(forKey: "gap")) }
        if defaults.object(forKey: "accordionPadding") != nil { config.accordionPadding = CGFloat(defaults.double(forKey: "accordionPadding")) }
        return config
    }()

    func setGap(_ value: CGFloat) {
        config.gap = value
        UserDefaults.standard.set(Double(value), forKey: "gap")
        apply()
    }

    private var trees: [String: LayoutTree] = [:]
    private var windowSpace: [WindowID: String] = [:]
    private var known: [WindowID: AXWindow] = [:]
    private var floating: Set<WindowID> = []
    private var observers: [pid_t: AXObserver] = [:]
    private var observedWindows: Set<WindowID> = []
    private var bars: [ObjectIdentifier: TabBarPanel] = [:]
    private var displays: [DisplaySpace] = []
    private var lastFocused: WindowID?
    private var refreshPending = false
    private var barsPending = false
    private var timer: Timer?
    /// Cuándo devTabs movió cada ventana por última vez: sus propios movimientos también llegan como avisos y no son del usuario.
    private var placedAt: [WindowID: Date] = [:]
    /// La ventana que el usuario está moviendo o redimensionando; mientras tanto no se acomoda ninguna.
    private var dragging: WindowID?
    /// Dónde está cada ventana que devTabs no acomoda, y dónde va la de cada lugar reservado.
    private var places: [WindowID: FreePlace] = [:]
    /// Las flotantes que se cerraron hace poco, por si su app se vuelve a abrir.
    private var closedFloats: [ClosedFloat] = []
    /// De qué proceso era cada flotante: cuando se cierra ya no se le puede preguntar.
    private var floatProcess: [WindowID: pid_t] = [:]
    private var settledAt = Date.distantPast
    /// Si no había un botón apretado, la movió su app u otra herramienta.
    private var draggedByMouse = false
    /// Lo que se fue guardando y cerrando, para que un reinicio no guarde la distribución a medio cerrar.
    private var history = LayoutHistory()
    /// Lo último que se guardó en disco, para no escribir si nada cambió.
    private var lastSaved: Data?
    /// Ventanas que el usuario volvió a acomodar con G: no pasan a flotar solas aunque no llenen su lugar.
    private var tiledByUser: Set<WindowID> = []
    /// Pestañas de atrás que cambiaron de título desde la última vez que se miraron.
    private var activity: Set<WindowID> = []
    /// La ventana en zoom temporal y su workspace.
    private var zoomed: (window: WindowID, key: String)?
    /// Mientras la Mac o los monitores duermen, y hasta 3 s después del último cambio de monitores, macOS mueve ventanas entre
    /// monitores y renumera los Spaces: devTabs no lee ni acomoda nada hasta que todo se asiente.
    private var asleep = false
    private var settling = false
    private var settleWork: DispatchWorkItem?
    /// Las apps normales (con ventanas y en el Dock). Preguntarle a cada proceso de la Mac su tipo es lo que más cuesta de una
    /// revisión, así que se arma de nuevo sólo cuando una app abre, cierra o se activa.
    private var regularApps: [NSRunningApplication]?
    /// Desde cuándo una ventana de un árbol sigue en su Space pero fuera de pantalla.
    private var offscreenSince: [WindowID: Date] = [:]
    /// De qué app es cada ventana acomodada o flotante, y la de cada lugar reservado. Los títulos de las ventanas en pantalla se
    /// actualizan cada 5 min y al salir: más seguido, cada cambio de título (una terminal, un spinner) escribiría el archivo.
    private var identities: [WindowID: WindowIdentity] = [:]
    private var titlesRefreshedAt = Date()
    /// Qué escritorio de su monitor es cada workspace, para encontrarlo después de un reinicio.
    private var desktopOrdinals: [String: Int] = [:]
    /// Después de un reinicio, los lugares guardados que esperan su ventana. Ocupan su lugar en el árbol, ocultos.
    private var slots: [WindowID: Slot] = [:]
    private var filledSlots = 0
    /// Ventanas que aparecieron durante la restauración sin un lugar para ellas: si su título cambia al terminar de cargar, se busca otra vez.
    private var unplaced: Set<WindowID> = []
    /// Las que esta revisión llevó a otro escritorio: la lista de ventanas a la vista se armó antes y todavía las incluye.
    private var sent: Set<WindowID> = []
    /// Hasta cuándo una app que se abre ocupa lugares guardados; `nil` mientras devTabs espera para abrir las que faltan.
    private var restoreDeadline: Date?
    private var restoreReported = false
    private var filledFloating = 0
    /// La ventana más nueva al vencer el plazo: macOS numera las ventanas en orden, así que las de número mayor son posteriores.
    private var lastRestoredWindow: WindowID?
    private var lastAppLaunch = Date()
    /// Desde que se pide cerrar sesión o apagar, las apps se cierran de a una: queda guardado lo que había en ese momento.
    private var keepSaved = false

    /// Una ventana que no está en pantalla pero sigue viva: minimizada, o de una app oculta con ⌘H.
    private static func isDormant(_ window: AXWindow) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated else { return false }
        return app.isHidden || AX.bool(window.element, kAXMinimizedAttribute)
    }

    // MARK: - Bitácora de actividad

    /// Dentro de una acción que ya se está anotando, lo que provoca queda en esa misma línea.
    private var recording = false

    /// Hace `body` y lo anota con lo que cambió en los workspaces. Con `onlyIfChanged`, sólo si cambió algo.
    func record(_ action: String, _ source: ActivitySource, window: @autoclosure () -> WindowID? = nil, detail: [String: String] = [:],
                onlyIfChanged: Bool = false, _ body: () -> Void) {
        guard Journal.enabled, !recording else { return body() }
        recording = true
        defer { recording = false }
        var event = ActivityEvent(time: Date(), action: action, source: source, detail: detail)
        let target = window()
        event.window = target.map { described($0, identities) }
        let before = layoutState()
        let identitiesBefore = identities   // al guardar se olvidan las de las ventanas que se fueron
        body()
        let after = layoutState()
        let changes = layoutChanges(from: before.layouts, to: after.layouts)
        guard !onlyIfChanged || !changes.isEmpty else { return }
        func list(_ windows: Set<WindowID>, _ names: [WindowID: WindowIdentity]) -> [ActivityEvent.Window]? {
            windows.isEmpty ? nil : windows.sorted().map { described($0, names) }
        }
        event.changes = changes.isEmpty ? nil : changes
        event.appeared = list(after.windows.subtracting(before.windows), identities)
        event.gone = list(before.windows.subtracting(after.windows), identitiesBefore)
        event.workspace = target.flatMap { windowSpace[$0] }.map(workspaceName)
        event.focused = lastFocused
        Journal.write(event)
    }

    /// Anota la distribución entera: el punto de partida para leer los cambios que siguen.
    func recordState(_ action: String, _ source: ActivitySource) {
        guard Journal.enabled else { return }
        let state = layoutState()
        var event = ActivityEvent(time: Date(), action: action, source: source)
        event.changes = layoutChanges(from: [:], to: state.layouts)
        event.appeared = state.windows.sorted().map { described($0, identities) }
        event.focused = lastFocused
        Journal.write(event)
    }

    /// La distribución de cada workspace y las ventanas que tienen, sin los lugares reservados.
    private func layoutState() -> (layouts: [String: String], windows: Set<WindowID>) {
        var layouts: [String: String] = [:]
        for (key, tree) in trees.sorted(by: { $0.key < $1.key }) where !tree.windows.isEmpty {
            layouts[workspaceName(key), default: ""] += tree.summary
        }
        if !floating.isEmpty { layouts["flotantes"] = floating.sorted().map(String.init).joined(separator: " ") }
        let windows = Set(trees.values.flatMap(\.windows)).union(floating)
        return (layouts, windows.filter { $0 < Self.firstSlot })
    }

    /// "<monitor>/<escritorio>", contando desde 1: a diferencia del número de Space, es el mismo después de un reinicio.
    private func workspaceName(_ key: String) -> String {
        guard let ordinal = desktopOrdinals[key] else { return key }
        return "\(key.prefix(8))/\(ordinal + 1)"
    }

    private func described(_ window: WindowID, _ names: [WindowID: WindowIdentity]) -> ActivityEvent.Window {
        let live = known[window].flatMap { AX.string($0.element, kAXTitleAttribute) }
        let app = names[window]?.bundleID ?? known[window].flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        return ActivityEvent.Window(id: window, app: app ?? "", title: live ?? names[window]?.title ?? "")
    }

    private func recordApp(_ action: String, _ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.activationPolicy == .regular else { return }
        Journal.write(ActivityEvent(time: Date(), action: action, source: .system, detail: ["app": app.bundleIdentifier ?? app.localizedName ?? ""]))
    }

    // MARK: - Guardar y recuperar

    /// Los árboles con sus stacks y acordeones, las ventanas flotantes, de qué app es cada ventana y qué escritorio de su monitor
    /// es cada workspace. Los números de ventana y de Space valen dentro de una sesión de macOS: en la misma sesión vuelve todo
    /// lo que siga abierto y lo que se cerró se descarta; en una sesión nueva cada ventana guardada deja un lugar reservado.
    private struct SavedState: Codable {
        var trees: [String: TreeSnapshot]
        var floating: [WindowID]
        var session: String?
        var windows: [SavedWindow]?
        var desktops: [String: Int]?
    }

    private struct SavedWindow: Codable {
        var id: WindowID
        var identity: WindowIdentity
        var place: FreePlace?
    }

    private static let stateURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/devTabs/layout.json")
    /// La distribución tal como estaba antes de la última restauración, que enseguida se pisa.
    private static let previousURL = stateURL.deletingLastPathComponent().appendingPathComponent("layout-previous.json")

    /// El arranque de la Mac y el inicio de sesión: macOS numera de nuevo las ventanas y los Spaces en cada sesión.
    private static let session: String = {
        var id = SecuritySessionId()
        var attributes = SessionAttributeBits()
        _ = SessionGetInfo(SecuritySessionId(bitPattern: -1), &id, &attributes)   // -1: la sesión de este proceso
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &boot, &size, nil, 0)
        return "\(boot.tv_sec)-\(id)"
    }()

    /// Los lugares reservados usan números que macOS no llega a darle a una ventana.
    private static let firstSlot: WindowID = 0xF000_0000

    private func restore() {
        guard let data = try? Data(contentsOf: Self.stateURL),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        lastSaved = data
        // Sin sesión es un archivo de una versión anterior, que no sabe de qué app es cada ventana.
        let sameSession = state.session == nil || state.session == Self.session
        if sameSession { history.save(data, at: Date()) } else { try? data.write(to: Self.previousURL, options: .atomic) }
        // Sólo cuentan las ventanas de apps normales: un número viejo puede ser hoy el de una ventana del sistema.
        let regular = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
        let owners = sameSession ? Self.windowOwners().filter { regular.contains($0.value) } : [:]
        let existing = Set(owners.keys)
        let saved = Dictionary((state.windows ?? []).map { ($0.id, $0.identity) }, uniquingKeysWith: { first, _ in first })
        let desktops = Spaces.managed().desktops
        let savedPlaces = Dictionary((state.windows ?? []).compactMap { window in window.place.map { (window.id, $0) } },
                                     uniquingKeysWith: { first, _ in first })
        func place(of window: WindowID) -> FreePlace? {
            guard var place = savedPlaces[window] else { return nil }
            if !sameSession {
                guard let ordinal = state.desktops?[place.workspace],
                      let key = remappedKey(place.workspace, ordinal: ordinal, desktops: desktops) else { return nil }
                place.workspace = key
            }
            return place
        }
        // Una ventana que no se guardó con su app (archivo de una versión anterior) se reconoce por su dueño, sin título.
        func identity(of window: WindowID) -> WindowIdentity? {
            saved[window] ?? owners[window].flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                .map { WindowIdentity(bundleID: $0, title: "") }
        }
        var next = Self.firstSlot
        // En una sesión nueva, toda ventana guardada deja un lugar; en la misma, sólo los lugares que todavía esperaban.
        func reserve(_ window: WindowID, key: String?) -> WindowID? {
            guard !existing.contains(window), !sameSession || window >= Self.firstSlot, let identity = saved[window] else { return nil }
            let slot = next
            next += 1
            slots[slot] = Slot(identity: identity, key: key)
            identities[slot] = identity
            places[slot] = place(of: window)
            return slot
        }
        for oldKey in state.trees.keys.sorted() {
            guard let snapshot = state.trees[oldKey] else { continue }
            let ordinal = state.desktops?[oldKey]
            let key = sameSession ? oldKey : ordinal.flatMap { remappedKey(oldKey, ordinal: $0, desktops: desktops) }
            guard let key, trees[key] == nil else {
                Log.write("workspace \(oldKey) descartado con \(LayoutTree(snapshot: snapshot).windows.count) ventanas: "
                          + (key == nil ? "no encuentro su escritorio (\(ordinal.map { String($0 + 1) } ?? "sin número"))" : "su escritorio ya tiene otro"))
                continue
            }
            let tree = LayoutTree(snapshot: snapshot)
            var renamed: [WindowID: WindowID] = [:]
            for window in tree.windows where !existing.contains(window) { renamed[window] = reserve(window, key: key) }
            tree.reserve(renamed, keeping: existing)
            guard !tree.windows.isEmpty else { continue }
            trees[key] = tree
            desktopOrdinals[key] = ordinal
            for window in tree.windows where existing.contains(window) {
                windowSpace[window] = key
                identities[window] = identity(of: window)
                places[window] = place(of: window)
            }
        }
        for window in state.floating {
            if existing.contains(window) {
                floating.insert(window)
                identities[window] = identity(of: window)
                places[window] = place(of: window)
            } else {
                _ = reserve(window, key: nil)
            }
        }
        Log.write("recuperados \(trees.count) workspaces con \(windowSpace.count) ventanas")
        guard !slots.isEmpty else { return }
        let apps = Set(slots.values.map(\.identity.bundleID)).count
        Log.write("\(sameSession ? "misma sesión" : "sesión nueva"): \(slots.count) lugares esperan ventanas de \(apps) apps")
        openMissingApps(since: Date())
    }

    /// Al iniciar sesión macOS reabre las apps de a una. Cuando pasan 20 s sin que se abra ninguna (2 min como mucho), devTabs abre,
    /// sin traerlas adelante, las que tenían lugares y no volvieron. Desde ahí sus ventanas tienen 1 min más, y al menos 3 desde
    /// que arrancó devTabs, para ocupar su lugar.
    private func openMissingApps(since start: Date) {
        let now = Date()
        if now.timeIntervalSince(lastAppLaunch) < 20 && now.timeIntervalSince(start) < 120 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.openMissingApps(since: start) }
            return
        }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        var opened: [String] = []
        for bundle in Set(slots.values.map(\.identity.bundleID)).subtracting(running).sorted() {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { continue }
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            opened.append(url.deletingPathExtension().lastPathComponent)
        }
        if !opened.isEmpty { Log.write("abro las apps que no volvieron: \(opened.joined(separator: ", "))") }
        restoreDeadline = max(start.addingTimeInterval(180), now.addingTimeInterval(60))
    }

    /// Las ventanas que se crean después de vencer el plazo entran como nuevas: no ocupan lugares guardados.
    private func canRestore(_ window: WindowID) -> Bool { !slots.isEmpty && lastRestoredWindow.map { window <= $0 } ?? true }

    /// Una ventana que aparece ocupa enseguida el lugar que tiene su mismo título. Las demás esperan a `placeLeftovers`.
    private func claimSlot(_ window: WindowID, in key: String, floats: Bool = false) -> Bool {
        guard canRestore(window), let identity = identities[window],
              let slot = exactSlot(for: ReturnedWindow(identity: identity, key: key, floats: floats), slots: slots, anywhere: restoring) else { return false }
        return fill(slot, with: window, in: key, recognized: true)
    }

    /// Reparte los lugares que quedan entre las ventanas que volvieron con otro título (ver `matchSlots`). Al abrirse, muchas
    /// todavía no tienen el definitivo: se compara por palabras cuando pasan 15 s sin que se abra otra app, y recién a los 30 se
    /// decide sin que el título diga nada. Justo antes de vencer el plazo se reparte lo que quede.
    private func placeLeftovers(at now: Date) {
        unplaced = unplaced.filter { windowSpace[$0] != nil || floating.contains($0) }
        guard let deadline = restoreDeadline, !slots.isEmpty, !unplaced.isEmpty else { return }
        let quiet = now.timeIntervalSince(lastAppLaunch), last = now > deadline.addingTimeInterval(-5)
        guard last || quiet > 15 else { return }
        var windows: [WindowID: ReturnedWindow] = [:]
        for window in unplaced where dragging != window {
            guard let ax = known[window], let frame = AX.frame(ax.element), let key = display(containing: frame)?.key else { continue }
            if let title = AX.string(ax.element, kAXTitleAttribute) { identities[window]?.title = title }
            guard let identity = identities[window] else { continue }
            windows[window] = ReturnedWindow(identity: identity, key: windowSpace[window] ?? key, floats: floating.contains(window))
        }
        guard !windows.isEmpty else { return }
        let matches = matchSlots(windows, slots: slots, anywhere: restoring, guess: last || quiet > 30,
                                 incomplete: appsWithUnseenWindows(upTo: lastRestoredWindow ?? .max))
        for match in matches {
            guard let key = windows[match.window]?.key else { continue }
            // Si macOS no deja llevarla a su escritorio, se queda donde está: no se insiste en cada revisión.
            if !fill(match.slot, with: match.window, in: key, recognized: match.recognized) { unplaced.remove(match.window) }
        }
    }

    private func fill(_ slot: WindowID, with window: WindowID, in key: String, recognized: Bool) -> Bool {
        guard let identity = identities[window], let target = slots[slot] else { return false }
        if let slotKey = target.key {
            guard trees[slotKey]?.contains(slot) == true, slotKey == key || send(window, to: slotKey) else { return false }
            if let old = windowSpace[window] { trees[old]?.remove(window) }
            guard trees[slotKey]?.fill(slot, with: window) == true else { return false }
            windowSpace[window] = slotKey
        } else {
            if let old = windowSpace.removeValue(forKey: window) { trees[old]?.remove(window) }
            floating.insert(window)
            filledFloating += 1
        }
        if let place = places.removeValue(forKey: slot), isFree(window) {
            // Una flotante no pertenece a un workspace: se la lleva al suyo sólo si el título confirma que es la misma.
            if target.key != nil || place.workspace == key || (restoring && recognized && send(window, to: place.workspace)) {
                places[window] = place
                putBack(window)
                // Muchas apps terminan de ubicar su ventana un momento después de mostrarla.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    if self?.places[window]?.frame == place.frame { self?.putBack(window) }
                }
                returned.insert(place.workspace)
            }
        }
        unplaced.remove(window)
        var event = ActivityEvent(time: Date(), action: "restaurar", source: .devTabs,
                                  detail: ["título guardado": target.identity.title, "apareció en": workspaceName(key),
                                           "reconocida por": identity.title == target.identity.title ? "título" : recognized ? "palabra" : "descarte"])
        event.window = described(window, identities)
        event.workspace = target.key.map(workspaceName) ?? "flotantes"
        Journal.write(event)
        slots[slot] = nil
        identities[slot] = nil
        filledSlots += 1
        return true
    }

    // MARK: - Distribución libre

    /// Workspaces a los que volvió una ventana: al terminar la revisión se rehace qué ventana tapa a cuál.
    private var returned: Set<String> = []
    /// Workspaces donde se están subiendo las ventanas: el orden que se ve ahí todavía no es el que vale.
    private var reorder: Set<String> = []

    /// Una ventana que devTabs no acomoda: flota o su workspace tiene el tiling apagado.
    private func isFree(_ window: WindowID) -> Bool {
        floating.contains(window) || windowSpace[window].flatMap { trees[$0] }.map { !$0.enabled && $0.contains(window) } ?? false
    }

    private func rememberPlace(_ window: WindowID) {
        guard isFree(window), let ax = known[window], let frame = AX.frame(ax.element), let display = display(containing: frame) else { return }
        places[window] = FreePlace(workspace: display.key, frame: frame, on: display.frame, order: places[window]?.order ?? 0)
    }

    private func putBack(_ window: WindowID) {
        guard dragging != window, let place = places[window], isFree(window), let ax = known[window],
              let display = displays.first(where: { place.workspace.hasPrefix("\($0.uuid)#") }) else { return }
        setFrameIfNeeded(ax, place.rect(on: display.frame))
    }

    /// Rehace qué ventana tapa a cuál, si cambió. Subir una ventana no alcanza: las de la app activa quedan siempre por encima de
    /// las demás. Por eso se enfoca cada una, de atrás para adelante, y al final el foco vuelve a donde estaba si era otro lugar.
    private func raiseInOrder(_ workspace: String) {
        let frontToBack = Self.onScreenWindows().map(\.id)
        let windows = backToFront(places, in: workspace).filter { known[$0] != nil && frontToBack.contains($0) }
        guard windows != frontToBack.reversed().filter({ windows.contains($0) }) else { return }
        let focused = focusedWindowID()
        let steps = windows + [focused].compactMap { $0 }.filter { known[$0] != nil && !windows.contains($0) }
        reorder.insert(workspace)
        for (index, window) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(index)) { [weak self] in self?.focusWindow(window) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(steps.count + 1)) { [weak self] in
            self?.reorder.remove(workspace)
        }
    }

    /// Lo que se recuerda de las ventanas libres a la vista: su lugar, si es la primera vez que se ven ahí, y cuál tapa a cuál.
    /// Los movimientos de después se anotan en `finishDrag`.
    private func updatePlaces(_ visible: [String: [WindowID]], frontToBack: [WindowID]) {
        places = places.filter { slots[$0.key] != nil || isFree($0.key) }
        for (key, windows) in visible {
            let free = windows.filter { isFree($0) && !sent.contains($0) }
            for window in free where places[window]?.workspace != key && dragging != window { rememberPlace(window) }
            guard !restoring, !returned.contains(key), !reorder.contains(key) else { continue }   // el orden guardado vale hasta que vuelvan todas
            let shown = Set(free)
            for (order, window) in frontToBack.filter({ shown.contains($0) }).enumerated() { places[window]?.order = order }
        }
    }

    /// Recuerda dónde estaba una flotante que se cerró, por si su app se reabre enseguida.
    private func forgetFloat(_ window: WindowID, at now: Date) {
        floating.remove(window)
        if let app = identities[window]?.bundleID { history.windowClosed(of: app, at: now) }
        guard let identity = identities[window], let place = places[window], let process = floatProcess[window] else { return }
        closedFloats.append(ClosedFloat(identity: identity, process: process, place: place, closedAt: now))
    }

    /// Las flotantes de una app que se cerró y se volvió a abrir enseguida vuelven a flotar en su lugar, aunque sea otro escritorio.
    /// Devuelve las que volvieron.
    private func returnClosedFloats(_ visible: [String: [WindowID]], at now: Date) -> Set<WindowID> {
        closedFloats.removeAll { $0.isExpired(at: now) }
        guard !closedFloats.isEmpty else { return [] }
        var back: Set<WindowID> = []
        // De la de más adelante a la de más atrás, para que `openOrder` les devuelva el orden que tenían.
        for closed in closedFloats.sorted(by: { $0.place.order < $1.place.order }) {
            let candidates = visible.flatMap { key, windows in windows.map { (key: key, window: $0) } }
            let found = candidates.first { _, window in
                guard !back.contains(window), self.dragging != window, let ax = self.known[window],
                      let bundle = self.identities[window]?.bundleID, bundle == closed.identity.bundleID else { return false }
                let title = AX.string(ax.element, kAXTitleAttribute) ?? ""
                return closed.matches(WindowIdentity(bundleID: bundle, title: title), process: ax.pid, at: now)
            }
            guard let found else { continue }
            let window = found.window
            closedFloats.removeAll { $0 == closed }
            guard found.key == closed.place.workspace || send(window, to: closed.place.workspace) else { continue }
            if let old = windowSpace.removeValue(forKey: window) { trees[old]?.remove(window) }
            floating.insert(window)
            identities[window]?.title = closed.identity.title
            places = openOrder(closed.place.order, in: closed.place.workspace, places: places)
            places[window] = closed.place
            putBack(window)
            // Muchas apps terminan de ubicar su ventana un momento después de mostrarla.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                if self?.places[window]?.frame == closed.place.frame { self?.putBack(window) }
            }
            returned.insert(closed.place.workspace)
            back.insert(window)
            var event = ActivityEvent(time: now, action: "volver a su lugar", source: .devTabs, detail: ["apareció en": workspaceName(found.key)])
            event.window = described(window, identities)
            event.workspace = workspaceName(closed.place.workspace)
            Journal.write(event)
        }
        return back
    }

    /// «Reacomodar»: además de revisar todo, las ventanas libres a la vista vuelven al último lugar donde las dejó el usuario.
    func rearrange() {
        refresh()
        for display in displays where !display.isFullscreen {
            for window in backToFront(places, in: display.key) { putBack(window) }
            raiseInOrder(display.key)
        }
    }

    /// Sólo mientras dura la restauración se llevan ventanas a otro escritorio: después, un título repetido no las mueve.
    private var restoring: Bool { !slots.isEmpty && restoreDeadline.map { Date() <= $0 } ?? true }

    /// Lleva una ventana al escritorio de otro workspace y espera a que llegue. Para cambiar de monitor primero hay que ponerla
    /// sobre él: macOS la pasa al escritorio que ese monitor muestra.
    private func send(_ window: WindowID, to key: String) -> Bool {
        func wait(_ arrived: () -> Bool) -> Bool {
            for _ in 0..<25 {
                if arrived() { return true }
                usleep(20_000)
            }
            return arrived()
        }
        let parts = key.split(separator: "#")
        guard parts.count == 2, let space = Int(parts[1]), let ax = known[window],
              let target = displays.first(where: { $0.uuid == parts[0] }) else { return false }
        if let frame = AX.frame(ax.element), display(containing: frame)?.uuid != target.uuid {
            placedAt[window] = Date()
            AX.setPosition(ax.element, target.area.origin)
            guard wait({ Spaces.space(of: window) == target.spaceID }) else { return false }
        }
        if Spaces.space(of: window) != space { Spaces.move(window, to: space) }
        let arrived = wait { Spaces.space(of: window) == space }
        if arrived { sent.insert(window) }
        Log.write("ventana \(window) \(arrived ? "llevada" : "no se pudo llevar") a su escritorio \(key)")
        return arrived
    }

    /// Las apps con ventanas que ya existían al vencer el plazo y todavía no se acomodaron: están en un escritorio que no se miró.
    private func appsWithUnseenWindows(upTo last: WindowID) -> Set<String> {
        let bundles = Dictionary((regularApps ?? []).filter { !$0.isTerminated }.map { ($0.processIdentifier, $0.bundleIdentifier) },
                                 uniquingKeysWith: { first, _ in first })
        return Set(Self.windowOwners().compactMap { window, pid in
            guard window <= last, windowSpace[window] == nil, !floating.contains(window), let bundle = bundles[pid] ?? nil,
                  Spaces.space(of: window) != nil else { return nil }
            return bundle
        })
    }

    /// Pasado el plazo se descartan los lugares que ya no tienen quién los ocupe: los de apps sin ninguna ventana por acomodar.
    private func expireSlots() {
        guard let deadline = restoreDeadline, Date() > deadline, !slots.isEmpty else { return }
        if lastRestoredWindow == nil { lastRestoredWindow = Self.existingWindowIDs().max() ?? 0 }
        for window in unplaced.sorted() {
            var event = ActivityEvent(time: Date(), action: "sin lugar guardado", source: .devTabs)
            event.window = described(window, identities)
            event.workspace = windowSpace[window].map(workspaceName)
            Journal.write(event)
        }
        unplaced.removeAll()
        let waiting = appsWithUnseenWindows(upTo: lastRestoredWindow ?? 0)
        var dropped = 0
        for (slot, target) in slots where !waiting.contains(target.identity.bundleID) {
            if let key = target.key { trees[key]?.remove(slot) }
            slots[slot] = nil
            identities[slot] = nil
            dropped += 1
        }
        guard !restoreReported else { return }
        restoreReported = true
        Log.write("restauración: \(filledSlots) ventanas en su lugar (\(filledFloating) flotantes), \(dropped) lugares descartados, \(slots.count) siguen esperando")
    }

    /// Los títulos de ahora, para reconocer mejor cada ventana después de un reinicio.
    private func refreshTitles() {
        for (id, window) in known {
            if let title = AX.string(window.element, kAXTitleAttribute) { identities[id]?.title = title }
        }
    }

    /// Se pidió cerrar sesión, reiniciar o apagar: lo que se guarda ahora es lo que vuelve. Si el cierre se cancela, devTabs
    /// vuelve a guardar a los 2 min.
    private func keepCurrentLayout() {
        let now = Date()
        refreshTitles()
        save()
        keepSaved = true
        let start = history.closingStart(notice: now)
        if start < now, let before = history.layout(before: start) {
            if (try? before.data.write(to: Self.stateURL, options: .atomic)) != nil { lastSaved = before.data }
            Log.write("cierre de sesión pedido: macOS empezó a cerrar apps \(Int(now.timeIntervalSince(start).rounded(.up))) s antes; "
                      + "queda guardada la distribución anterior, con \(Self.windowCount(before.data)) ventanas")
        } else {
            Log.write("cierre de sesión pedido: queda guardada la distribución de ahora")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in self?.keepSaved = false }
    }

    private static func windowCount(_ data: Data) -> Int {
        (try? JSONDecoder().decode(SavedState.self, from: data))?.windows?.count ?? 0
    }

    private func save() {
        // Sin `timer` devTabs todavía no arrancó (espera el permiso de Accesibilidad): guardar borraría la distribución guardada.
        guard timer != nil, !keepSaved else { return }
        let kept = trees.filter { !$0.value.windows.isEmpty }
        let floats = floating.union(slots.filter { $0.value.key == nil }.keys)
        let tracked = Set(kept.values.flatMap(\.windows)).union(floats)
        identities = identities.filter { tracked.contains($0.key) }
        let homes = Set(places.values.map(\.workspace))
        let state = SavedState(trees: kept.mapValues(\.snapshot), floating: floats.sorted(), session: Self.session,
                               windows: identities.map { SavedWindow(id: $0.key, identity: $0.value, place: places[$0.key]) }.sorted { $0.id < $1.id },
                               desktops: desktopOrdinals.filter { kept[$0.key] != nil || homes.contains($0.key) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state), data != lastSaved else { return }
        history.save(data, at: Date())
        try? FileManager.default.createDirectory(at: Self.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? data.write(to: Self.stateURL, options: .atomic)) != nil { lastSaved = data }
    }

    /// La app dueña de cada ventana que existe, en cualquier Space.
    private static func windowOwners() -> [WindowID: pid_t] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        var owners: [WindowID: pid_t] = [:]
        for info in list {
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            owners[id] = pid
        }
        return owners
    }

    /// Todas las ventanas que existen, en cualquier Space: las que no están acá se cerraron.
    private static func existingWindowIDs() -> Set<WindowID> {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    // MARK: - Arranque

    func start() {
        // Una app colgada no traba a devTabs más de 0,3 s por consulta: fijado en el elemento del sistema, vale para todos.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        let workspace = NSWorkspace.shared.notificationCenter
        let refreshing: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
        ]
        for name in refreshing {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.scheduleRefresh() }
        }
        workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, Journal.enabled else { return }
            let visible = Spaces.current().map { self.workspaceName($0.key) }.joined(separator: " ")
            Journal.write(ActivityEvent(time: Date(), action: "cambio de escritorio", source: .system, detail: ["a la vista": visible]))
        }
        workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            self?.recordApp("app abierta", note)
            self?.regularApps = nil
            self?.lastAppLaunch = Date()
        }
        workspace.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            self?.keepCurrentLayout()
        }
        workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.observers[app.processIdentifier] = nil
            }
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.activationPolicy == .regular,
               let bundle = app.bundleIdentifier { self?.history.appClosed(bundle, at: Date()) }
            self?.recordApp("app cerrada", note)
            self?.regularApps = nil
            self?.scheduleRefresh()
        }
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.regularApps = nil   // una app que recién pasa a tener ventanas suele activarse
            self?.handleFocus()
            self?.scheduleRefresh()
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.settle(asleep: true) }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.settle(asleep: false) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.settle(asleep: nil)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        restore()
        refresh()
        recordState("inicio", .devTabs)
        Log.write("devTabs iniciado con \(known.count) ventanas en \(displays.count) monitores")
    }

    func stop() {
        timer?.invalidate()
        refreshTitles()
        save()
        bars.values.forEach { $0.orderOut(nil) }
        bars.removeAll()
    }

    // MARK: - Eventos

    func handle(_ notification: String, element: AXUIElement) {
        switch notification {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            handleFocus()
            scheduleRefresh()
        case kAXTitleChangedNotification:
            noteActivity(element)
            scheduleBars()
        case kAXWindowMovedNotification, kAXWindowResizedNotification:
            userMoved(element)
        default:
            scheduleRefresh()
        }
    }

    /// Un movimiento que no hizo devTabs es del usuario: se espera a que suelte el mouse antes de acomodar nada.
    private func userMoved(_ element: AXUIElement) {
        guard let window = AX.windowID(element) else { return }
        if let placed = placedAt[window], Date().timeIntervalSince(placed) < 0.5 { return }
        let first = dragging == nil
        if first { draggedByMouse = NSEvent.pressedMouseButtons != 0 }
        dragging = window
        if first { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.finishDrag() } }
    }

    /// Al soltar: el borde de la ventana activa de un accordion fija cuánto asoman las de atrás (y queda como franja por
    /// omisión); el borde compartido con otra ventana corre la división. Si sólo se movió, vuelve a su lugar.
    private func finishDrag() {
        guard let window = dragging else { return }
        if NSEvent.pressedMouseButtons != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.finishDrag() }
            return
        }
        dragging = nil
        let frame = known[window].flatMap { AX.frame($0.element) }.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" }
        record("mover o cambiar tamaño", draggedByMouse ? .mouse : .system, window: window, detail: frame.map { ["quedó en": $0] } ?? [:]) {
            settleDrag(window)
        }
        if draggedByMouse {
            unplaced.remove(window)   // el usuario ya eligió dónde va
            rememberPlace(window)
            save()
        } else {
            // La movió su app u otra herramienta y vale como lugar nuevo, salvo que haya sido macOS por un cambio de monitores.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, !self.settling, Date().timeIntervalSince(self.settledAt) > 10, self.dragging != window else { return }
                self.rememberPlace(window)
            }
        }
    }

    private func settleDrag(_ window: WindowID) {
        if zoomed?.window != window, let key = windowSpace[window], let tree = trees[key], tree.enabled, let display = displays.first(where: { $0.key == key }),
           let ax = known[window], let frame = AX.frame(ax.element) {
            if let peek = tree.adjustPeek(window, toFit: frame, area: display.area, config: config) {
                config.accordionPadding = peek
                UserDefaults.standard.set(Double(peek), forKey: "accordionPadding")
            }
            tree.resizeTile(window, to: frame, area: display.area, config: config)
        }
        refresh()
    }

    /// Frena la lectura de ventanas; al despertar o tras un cambio de monitores, la retoma cuando pasan 3 s sin otro cambio.
    private func settle(asleep: Bool?) {
        Journal.write(ActivityEvent(time: Date(), action: asleep.map { $0 ? "dormir" : "despertar" } ?? "cambio de monitores", source: .system))
        if let asleep { self.asleep = asleep }
        settling = true
        settledAt = Date()
        settleWork?.cancel()
        guard !self.asleep else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.settling = false
            self?.refresh()
        }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.refreshPending = false
            self?.refresh()
        }
    }

    private func scheduleBars() {
        guard !barsPending else { return }
        barsPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.barsPending = false
            self?.apply(frames: false)
        }
    }

    /// Si el foco cae en una pestaña de atrás (⌘Tab, clic), esa pasa a ser la activa de su stack.
    /// Una pestaña de atrás cambió de título (una tarea terminó, una página cargó): queda marcada hasta que se la mira.
    private func noteActivity(_ element: AXUIElement) {
        guard let window = AX.windowID(element), let key = windowSpace[window],
              let tile = trees[key]?.tile(containing: window), tile.isStack, tile.activeWindow != window else { return }
        activity.insert(window)
    }

    /// La ventana está en el Space que su monitor muestra ahora, según el servidor de ventanas y no según la última revisión.
    private func isOnVisibleSpace(_ window: WindowID, _ key: String) -> Bool {
        Spaces.current().contains { $0.key == key && (Spaces.space(of: window) ?? $0.spaceID) == $0.spaceID }
    }

    private func isTiledAndVisible(_ window: WindowID, in key: String) -> Bool {
        guard let tree = trees[key] else { return false }
        return tree.contains(window) && !tree.hidden.contains(window) && !floating.contains(window)
    }

    /// Zoom temporal: la ventana enfocada ocupa todo su monitor por encima de las demás, que no se mueven. La misma tecla la
    /// devuelve; también termina al enfocar otra ventana de ese workspace o al usar otro comando.
    func toggleZoom() {
        guard let context = focusedContext(), isTiledAndVisible(context.window, in: context.display.key) else { return }
        if zoomed?.window == context.window {
            zoomed = nil
        } else {
            zoomed = (context.window, context.display.key)
        }
        apply()
        focusWindow(context.window)
    }

    private func endZoom() {
        guard zoomed != nil else { return }
        zoomed = nil
        apply()
    }

    /// Al cambiar de Space, la app puede informar todavía su ventana del Space que se deja: activarla o subirla haría que macOS
    /// vuelva a ese Space. Se ignora y se mira otra vez cuando el cambio terminó.
    private func handleFocus(retry: Bool = true) {
        guard let window = focusedWindowID(), let key = windowSpace[window], let tree = trees[key] else { return }
        guard isOnVisibleSpace(window, key) else {
            Log.write("ignoro el foco de la ventana \(window): está en un Space que no se ve")
            if retry { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.handleFocus(retry: false) } }
            return
        }
        record("foco", .system, window: window, onlyIfChanged: lastFocused == window) {
            lastFocused = window
            activity.remove(window)
            if let zoom = zoomed, zoom.key == key, zoom.window != window { endZoom() }
            if tree.activate(window) {
                apply()
                restack(window)
                if let ax = known[window] { AX.perform(ax.element, kAXRaiseAction) }
            }
        }
    }

    // MARK: - Lectura de ventanas

    func refresh() {
        guard !settling else { return }
        record("revisión", .system, onlyIfChanged: true) { readWindows() }
    }

    private func readWindows() {
        displays = Spaces.current()
        sent.removeAll()
        let frontToBack = Self.onScreenWindows().map(\.id)
        let onScreen = Set(frontToBack)
        var seen: [WindowID: AXWindow] = [:]
        var alive: [WindowID: AXWindow] = [:]   // también las minimizadas y las de apps ocultas
        var visible: [String: [WindowID]] = [:]
        let me = getpid()
        let apps = regularApps ?? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
        regularApps = apps
        for app in apps where !app.isTerminated {
            let pid = app.processIdentifier
            let appElement = AXUIElementCreateApplication(pid)
            observe(pid: pid, app: appElement)
            for element in AX.windows(of: appElement) {
                guard let id = AX.windowID(element) else { continue }
                let window = AXWindow(element: element, pid: pid, id: id)
                alive[id] = window
                guard !app.isHidden, onScreen.contains(id), AX.isManageable(element),
                      let frame = AX.frame(element), let display = display(containing: frame), !display.isFullscreen else { continue }
                seen[id] = window
                observe(window)
                if identities[id] == nil, let bundle = app.bundleIdentifier {
                    identities[id] = WindowIdentity(bundleID: bundle, title: AX.string(element, kAXTitleAttribute) ?? "")
                }
                // Mientras macOS cambia de Space, las ventanas del Space anterior siguen en pantalla un instante: sólo cuenta
                // la que el servidor de ventanas ya ubica en el Space visible de ese monitor.
                if let space = Spaces.space(of: id), space != display.spaceID { continue }
                visible[display.key, default: []].append(id)
            }
        }
        known = seen
        observedWindows.formIntersection(seen.keys)
        activity.formIntersection(alive.keys)
        placedAt = placedAt.filter { seen[$0.key] != nil }
        for windows in visible.values { for window in windows { offscreenSince[window] = nil } }
        let now = Date()

        // Un Space renumerado (al despertar, al reconectar un monitor) se queda con el árbol del Space que ya no existe, con sus
        // stacks y acordeones.
        let spaces = Spaces.managed()
        let liveSpaces = spaces.live
        for display in displays where !display.isFullscreen && trees[display.key]?.windows.isEmpty ?? true {
            guard let old = movedTree(showing: Set(visible[display.key] ?? []), on: display.uuid, trees: trees, liveSpaces: liveSpaces),
                  let tree = trees.removeValue(forKey: old) else { continue }
            trees[display.key] = tree
            for window in tree.windows { windowSpace[window] = display.key }
            for (window, place) in places where place.workspace == old { places[window]?.workspace = display.key }
            for index in closedFloats.indices where closedFloats[index].place.workspace == old { closedFloats[index].place.workspace = display.key }
            Log.write("el workspace \(old) ahora es \(display.key)")
        }

        let focused = focusedWindowID()
        var allWindows: Set<WindowID>?
        func exists(_ window: WindowID) -> Bool {
            let all = allWindows ?? Self.existingWindowIDs()
            allWindows = all
            return all.isEmpty || all.contains(window)   // vacía: macOS no respondió, no es que se cerraron todas
        }
        // Una flotante que se cerró se olvida: si no, después de un reinicio dejaría un lugar que nadie ocupa.
        for window in floating where alive[window] == nil && !exists(window) { forgetFloat(window, at: now) }
        let back = returnClosedFloats(visible, at: now)
        if !back.isEmpty { visible = visible.mapValues { $0.filter { !back.contains($0) } } }
        var inserted: [WindowID] = []
        for display in displays where !display.isFullscreen {
            let tree = trees[display.key] ?? newTree(display.key)
            let here = visible[display.key] ?? []
            let hereSet = Set(here)
            for window in tree.windows where !hereSet.contains(window) && slots[window] == nil {
                if let ax = alive[window], Self.isDormant(ax) {
                    tree.setHidden(window, true)   // minimizada o de una app oculta: conserva su lugar
                } else if exists(window), Spaces.space(of: window) ?? display.spaceID == display.spaceID {
                    // Sigue en este Space pero no está en pantalla. Por un instante es un cambio de Space a medias y se queda
                    // como está; si dura, la app la cerró sin destruirla (Claude la guarda para reabrirla): se oculta y
                    // conserva su lugar hasta que vuelva.
                    let since = offscreenSince[window] ?? now
                    offscreenSince[window] = since
                    if now.timeIntervalSince(since) > 1.5 { tree.setHidden(window, true) }
                } else {
                    if !exists(window), let app = identities[window]?.bundleID { history.windowClosed(of: app, at: now) }
                    offscreenSince[window] = nil
                    tree.remove(window)
                    floating.remove(window)
                    if windowSpace[window] == display.key { windowSpace[window] = nil }
                }
            }
            for window in here where tree.hidden.contains(window) && !floating.contains(window) {
                tree.setHidden(window, false)
            }
            for window in here where unplaced.contains(window) && tree.contains(window) && restoring {
                guard let ax = seen[window], let title = AX.string(ax.element, kAXTitleAttribute),
                      title != identities[window]?.title else { continue }
                identities[window]?.title = title
                _ = claimSlot(window, in: display.key)
            }
            for window in here where !floating.contains(window) && !tree.contains(window) {
                if let old = windowSpace[window], old != display.key {
                    trees[old]?.remove(window)
                }
                let resizable = seen[window].map { AX.isSettable($0.element, kAXSizeAttribute) } ?? false
                if claimSlot(window, in: display.key, floats: !resizable) {
                    inserted.append(window)
                    continue
                }
                if canRestore(window) { unplaced.insert(window) }
                guard resizable else {
                    floating.insert(window)   // una ventana que no deja cambiar su tamaño queda flotando
                    continue
                }
                let anchor = [focused, lastFocused].compactMap { $0 }.first { tree.contains($0) }
                tree.insert(window, focused: anchor, area: display.area, config: config)
                windowSpace[window] = display.key
                inserted.append(window)
            }
        }
        placeLeftovers(at: now)
        expireSlots()
        updatePlaces(visible, frontToBack: frontToBack)
        floatProcess = floatProcess.filter { floating.contains($0.key) }
        for window in floating { if let ax = alive[window] { floatProcess[window] = ax.pid } }
        if now.timeIntervalSince(titlesRefreshedAt) > 300 {
            titlesRefreshedAt = now
            refreshTitles()
        }
        for key in trees.keys {
            if let ordinal = desktopOrdinal(of: key, desktops: spaces.desktops) { desktopOrdinals[key] = ordinal }
        }
        apply()
        for workspace in returned { raiseInOrder(workspace) }
        returned.removeAll()
        if !inserted.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.floatFixedSize(inserted) }
        }
    }

    /// Una ventana recién acomodada que no crece hasta su lugar (Ajustes del Sistema, Calculadora) es de tamaño fijo: sale del
    /// layout y flota centrada. Las que no llegan a achicarse (tamaño mínimo) siguen acomodadas. Si el usuario la vuelve a
    /// acomodar con G, se respeta.
    private func floatFixedSize(_ windows: [WindowID]) {
        record("flotar por tamaño fijo", .devTabs, onlyIfChanged: true) { floatIfFixed(windows) }
    }

    private func floatIfFixed(_ windows: [WindowID]) {
        var changed = false
        for window in windows where !tiledByUser.contains(window) {
            guard let key = windowSpace[window], let tree = trees[key], tree.enabled, !tree.hidden.contains(window),
                  let display = displays.first(where: { $0.key == key }), let ax = known[window],
                  let expected = tree.expectedFrame(of: window, area: display.area, config: config),
                  let actual = AX.frame(ax.element),
                  actual.width < expected.width - 40 || actual.height < expected.height - 40 else { continue }
            tree.remove(window)
            windowSpace[window] = nil
            floating.insert(window)
            places[window] = nil   // se anota de nuevo ya centrada
            placedAt[window] = Date()
            AX.setPosition(ax.element, CGPoint(x: (display.area.midX - actual.width / 2).rounded(),
                                               y: (display.area.midY - actual.height / 2).rounded()))
            Log.write("ventana \(window) de tamaño fijo: queda flotando")
            changed = true
        }
        if changed { apply() }
    }

    // MARK: - Aplicar el layout

    func apply(frames: Bool = true) {
        let moveWindows = frames && dragging == nil
        if let zoom = zoomed, !isTiledAndVisible(zoom.window, in: zoom.key) { zoomed = nil }
        var live = Set<ObjectIdentifier>()
        for display in displays where !display.isFullscreen {
            guard let tree = trees[display.key], tree.enabled else { continue }
            let zoomedHere = zoomed?.key == display.key ? zoomed?.window : nil
            for layout in tree.layout(in: display.area, config: config) {
                if moveWindows {
                    for item in layout.frames where item.window != zoomedHere {
                        if let ax = known[item.window] { setFrameIfNeeded(ax, item.frame) }
                    }
                }
                // Con una ventana en zoom, las barras de ese workspace se esconden para no quedar encima de ella.
                guard zoomedHere == nil, let barRect = layout.barRect else { continue }
                let id = ObjectIdentifier(layout.tile)
                live.insert(id)
                let panel = bars[id] ?? makeBar(id)
                panel.bar.tabs = layout.frames.map { item in
                    let active = item.window == layout.activeWindow
                    if active { activity.remove(item.window) }
                    return TabItem(id: item.window, title: title(of: item.window), pid: known[item.window]?.pid ?? 0,
                                   active: active, activity: activity.contains(item.window))
                }
                let frame = Spaces.flip(barRect)
                if panel.frame != frame { panel.setFrame(frame, display: true) }
                if !panel.isVisible { panel.orderFrontRegardless() }
            }
            if moveWindows, let window = zoomedHere, let ax = known[window] {
                setFrameIfNeeded(ax, display.area.insetBy(dx: config.gap, dy: config.gap))
            }
        }
        for (id, panel) in bars where !live.contains(id) {
            panel.orderOut(nil)
            bars[id] = nil
        }
        save()
    }

    private func setFrameIfNeeded(_ window: AXWindow, _ frame: CGRect) {
        if let current = AX.frame(window.element),
           abs(current.minX - frame.minX) < 2, abs(current.minY - frame.minY) < 2,
           abs(current.width - frame.width) < 2, abs(current.height - frame.height) < 2 { return }
        placedAt[window.id] = Date()
        AX.setFrame(window.element, frame)
    }

    private func makeBar(_ id: ObjectIdentifier) -> TabBarPanel {
        let panel = TabBarPanel()
        panel.bar.onClick = { [weak self] window in
            self?.record("elegir pestaña", .mouse, window: window) { self?.selectTab(window) }
        }
        panel.bar.onReorder = { [weak self] window, index in
            self?.record("reordenar pestaña", .mouse, window: window, detail: ["a": "\(index)"]) { self?.reorderTab(window, to: index) }
        }
        bars[id] = panel
        return panel
    }

    private func title(of window: WindowID) -> String {
        guard let ax = known[window] else { return "" }
        if let title = AX.string(ax.element, kAXTitleAttribute), !title.isEmpty { return title }
        return NSRunningApplication(processIdentifier: ax.pid)?.localizedName ?? ""
    }

    // MARK: - Comandos

    /// En un stack, ← y → pasan de pestaña; desde la primera o la última, el foco sigue a la ventana vecina.
    func focus(_ direction: Direction) {
        guard let context = focusedContext() else { return }
        // Desde una ventana flotante, el foco va a la ventana acomodada más cercana de ese lado.
        if floating.contains(context.window), let frame = known[context.window].flatMap({ AX.frame($0.element) }) {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let ahead = context.tree.layout(in: context.display.area, config: config).filter { layout in
                switch direction {
                case .left: return layout.rect.midX < center.x
                case .right: return layout.rect.midX > center.x
                case .up: return layout.rect.midY < center.y
                case .down: return layout.rect.midY > center.y
                }
            }
            func distance(_ layout: TileLayout) -> CGFloat { hypot(layout.rect.midX - center.x, layout.rect.midY - center.y) }
            if let target = ahead.min(by: { distance($0) < distance($1) })?.activeWindow { focusWindow(target) }
            return
        }
        if direction == .left || direction == .right,
           let next = context.tree.step(context.window, forward: direction == .right) {
            apply()
            restack(next)
            focusWindow(next)
            return
        }
        if let tile = context.tree.tile(containing: context.window),
           let other = context.tree.neighbor(of: tile, direction, area: context.display.area, config: config),
           let target = other.activeWindow {
            focusWindow(target)
        } else if let display = display(beside: context.display, direction),
                  let target = trees[display.key]?.tiles.first?.activeWindow {
            focusWindow(target)
        }
    }

    func move(_ direction: Direction) {
        guard let context = focusedContext(), !floating.contains(context.window) else { return }
        zoomed = nil
        let result = context.tree.move(context.window, direction, area: context.display.area, config: config)
        if result == .none, let display = display(beside: context.display, direction) {
            context.tree.remove(context.window)
            let tree = trees[display.key] ?? newTree(display.key)
            tree.insert(context.window, focused: tree.tiles.last?.activeWindow, area: display.area, config: config)
            windowSpace[context.window] = display.key
        }
        apply()
        if result == .reordered { restack(context.window) }
        focusWindow(context.window)
    }

    /// Junta en un stack todas las ventanas del monitor y Space de la ventana enfocada; si ya están juntas, las separa.
    func toggleStack() {
        guard let context = focusedContext() else { return }
        zoomed = nil
        context.tree.toggleStackAll(context.window, area: context.display.area, config: config)
        apply()
        focusWindow(context.window)
    }

    func selectTab(_ window: WindowID) {
        guard let key = windowSpace[window], let tree = trees[key] else { return }
        zoomed = nil
        tree.activate(window)
        apply()
        restack(window)
        focusWindow(window)
    }

    /// Una pestaña soltada en otra posición de la barra. La activa no cambia.
    func reorderTab(_ window: WindowID, to index: Int) {
        guard let key = windowSpace[window], let tree = trees[key], tree.moveTab(window, to: index),
              let active = tree.tile(containing: window)?.activeWindow else { return }
        apply()
        restack(active)
        focusWindow(active)
    }

    /// En un acordeón de tres o más pestañas, las de atrás se apilan de la más lejana a la más cercana a la activa, para que
    /// cada franja muestre su propia ventana. La activa se sube después, al enfocarla.
    private func restack(_ window: WindowID) {
        guard let key = windowSpace[window], let tree = trees[key], let display = displays.first(where: { $0.key == key }),
              let layout = tree.layout(in: display.area, config: config).first(where: { $0.frames.contains { $0.window == window } }),
              layout.tile.mode == .accordion, layout.frames.count > 2,
              let active = layout.frames.firstIndex(where: { $0.window == layout.activeWindow }) else { return }
        let behind = layout.frames.indices.filter { $0 != active }.sorted { abs($0 - active) > abs($1 - active) }
        for index in behind {
            if let ax = known[layout.frames[index].window] { AX.perform(ax.element, kAXRaiseAction) }
        }
    }

    func toggleAccordion() {
        guard let context = focusedContext() else { return }
        zoomed = nil
        context.tree.toggleAccordion(context.window, area: context.display.area, config: config)
        apply()
    }

    func toggleOrientation() {
        guard let context = focusedContext() else { return }
        zoomed = nil
        context.tree.toggleOrientation(context.window)
        apply()
    }

    func resize(by delta: CGFloat) {
        guard let context = focusedContext() else { return }
        zoomed = nil
        context.tree.adjustRatio(context.window, by: delta)
        apply()
    }

    /// Flotar: la ventana sale del layout, queda centrada al 60 % × 70 % del monitor y adelante, y su lugar se guarda.
    /// Volver: ocupa otra vez exactamente ese lugar.
    func toggleFloat() {
        guard let window = focusedWindowID(), let ax = known[window] else { return }
        zoomed = nil
        if floating.remove(window) != nil {
            tiledByUser.insert(window)
            refresh()
            focusWindow(window)
            return
        }
        guard let key = windowSpace[window], let tree = trees[key], let display = displays.first(where: { $0.key == key }) else { return }
        tree.setHidden(window, true)
        floating.insert(window)
        places[window] = nil   // se anota de nuevo ya centrada
        apply()
        let a = display.area
        let target = CGRect(x: a.midX - a.width * 0.3, y: a.midY - a.height * 0.35, width: a.width * 0.6, height: a.height * 0.7).integral
        placedAt[window] = Date()
        AX.setFrame(ax.element, target)
        // Una app que no acepta ese tamaño (Ajustes del Sistema tiene ancho fijo) se centra con el tamaño que sí tomó.
        if let actual = AX.frame(ax.element), abs(actual.width - target.width) > 2 || abs(actual.height - target.height) > 2 {
            AX.setPosition(ax.element, CGPoint(x: (a.midX - actual.width / 2).rounded(), y: (a.midY - actual.height / 2).rounded()))
        }
        focusWindow(window)
    }

    /// Prende o apaga el tiling del Space visible en el monitor de la ventana enfocada.
    func toggleTiling() {
        guard let display = focusedDisplay() else { return }
        zoomed = nil
        let tree = trees[display.key] ?? newTree(display.key)
        tree.enabled.toggle()
        Log.write("tiling \(tree.enabled ? "prendido" : "apagado") en \(display.key)")
        tree.enabled ? refresh() : apply()
        tree.enabled ? noticeFloating(on: display) : Notice.close()
    }

    /// Las flotantes no se acomodan y nada en pantalla las distingue: sin este aviso, prender el tiling parece no hacer nada.
    private func noticeFloating(on display: DisplaySpace) {
        let apps = floating.sorted().compactMap { window -> String? in
            guard let ax = known[window], let frame = AX.frame(ax.element), self.display(containing: frame)?.key == display.key else { return nil }
            return NSRunningApplication(processIdentifier: ax.pid)?.localizedName
        }
        if let text = floatingNotice(apps: apps) { Notice.show(text, in: Spaces.flip(display.area)) }
    }

    // MARK: - Foco

    /// Apps que no informaron su ventana enfocada, para anotarlo en el log una sola vez.
    private var guessedApps: Set<pid_t> = []

    /// La ventana enfocada de la app de adelante. Si la app no la informa por Accesibilidad, vale su ventana de más adelante; si
    /// el foco está en un proceso sin ventanas, la de más adelante del monitor bajo el mouse. Nunca una ventana de otra app que
    /// el usuario dejó de mirar.
    func focusedWindowID() -> WindowID? {
        let app = NSWorkspace.shared.frontmostApplication
        if let app {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            if let window = AX.element(element, kAXFocusedWindowAttribute) ?? AX.element(element, kAXMainWindowAttribute),
               let id = AX.windowID(window) {
                return id
            }
        }
        let windows = Self.onScreenWindows()
        var guess = app.flatMap { app in windows.first { $0.pid == app.processIdentifier }?.id }
        if guess == nil, let mouse = mouseDisplay() {
            guess = windows.first { known[$0.id] != nil && display(containing: $0.bounds)?.key == mouse.key }?.id
        }
        if let app, let guess, guessedApps.insert(app.processIdentifier).inserted {
            Log.write("\(app.localizedName ?? "una app") no informa su ventana enfocada: uso la de adelante (\(guess))")
        }
        return guess
    }

    private func focusWindow(_ window: WindowID) {
        guard let ax = known[window] else { return }
        lastFocused = window
        activity.remove(window)
        AX.perform(ax.element, kAXRaiseAction)
        AX.set(ax.element, kAXMainAttribute, kCFBooleanTrue)
        // Sólo esa ventana: activar la app a secas puede traer otra suya que tape la pestaña activa de otro monitor.
        if FrontWindow.focus(pid: ax.pid, window: window) {
            AX.perform(ax.element, kAXRaiseAction)
        } else {
            AX.set(AXUIElementCreateApplication(ax.pid), kAXFrontmostAttribute, kCFBooleanTrue)
            NSRunningApplication(processIdentifier: ax.pid)?.activate()
        }
    }

    private func focusedContext() -> (window: WindowID, tree: LayoutTree, display: DisplaySpace)? {
        guard let window = focusedWindowID(), let key = windowSpace[window], let tree = trees[key],
              let display = displays.first(where: { $0.key == key }) else { return nil }
        return (window, tree, display)
    }

    private func focusedDisplay() -> DisplaySpace? {
        if let window = focusedWindowID(), let key = windowSpace[window], let display = displays.first(where: { $0.key == key }) {
            return display
        }
        return mouseDisplay() ?? displays.first
    }

    private func mouseDisplay() -> DisplaySpace? {
        let mouse = Spaces.flip(CGRect(origin: NSEvent.mouseLocation, size: .zero)).origin
        return displays.first { $0.frame.contains(mouse) }
    }

    // MARK: - Ayudas

    private func newTree(_ key: String) -> LayoutTree {
        let tree = LayoutTree()
        trees[key] = tree
        return tree
    }

    private func display(containing frame: CGRect) -> DisplaySpace? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let display = displays.first(where: { $0.frame.contains(center) }) { return display }
        func overlap(_ d: DisplaySpace) -> CGFloat {
            let i = d.frame.intersection(frame)
            return i.isNull ? 0 : i.width * i.height
        }
        return displays.max { overlap($0) < overlap($1) }
    }

    private func display(beside display: DisplaySpace, _ direction: Direction) -> DisplaySpace? {
        let a = display.frame
        let candidates = displays.filter { other in
            guard other.key != display.key, !other.isFullscreen else { return false }
            let b = other.frame
            switch direction {
            case .left: return b.midX < a.minX
            case .right: return b.midX > a.maxX
            case .up: return b.midY < a.minY
            case .down: return b.midY > a.maxY
            }
        }
        func distance(_ d: DisplaySpace) -> CGFloat { hypot(d.frame.midX - a.midX, d.frame.midY - a.midY) }
        return candidates.min { distance($0) < distance($1) }
    }

    private func observe(pid: pid_t, app: AXUIElement) {
        guard observers[pid] == nil else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, axObserverCallback, &observer) == .success, let observer else { return }
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification] {
            AXObserverAddNotification(observer, app, name as CFString, nil)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    private func observe(_ window: AXWindow) {
        guard !observedWindows.contains(window.id), let observer = observers[window.pid] else { return }
        for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                     kAXTitleChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification] {
            AXObserverAddNotification(observer, window.element, name as CFString, nil)
        }
        observedWindows.insert(window.id)
    }

    /// Las ventanas normales en pantalla, de la de más adelante a la de más atrás. `bounds` usa las coordenadas de Accesibilidad.
    private static func onScreenWindows() -> [(id: WindowID, pid: pid_t, bounds: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            return (id, pid, bounds)
        }
    }
}
