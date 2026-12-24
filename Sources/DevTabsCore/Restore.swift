/// De qué app era una ventana y qué título tenía: después de un reinicio macOS le da otro número, y es lo único que la reconoce.
public struct WindowIdentity: Codable, Equatable, Sendable {
    public var bundleID: String
    public var title: String

    public init(bundleID: String, title: String) {
        self.bundleID = bundleID
        self.title = title
    }
}

/// Un lugar guardado que espera su ventana después de un reinicio: `key` es su workspace, o `nil` si la ventana flotaba.
public struct Slot: Equatable, Sendable {
    public let identity: WindowIdentity
    public let key: String?

    public init(identity: WindowIdentity, key: String?) {
        self.identity = identity
        self.key = key
    }
}

/// Una ventana que volvió después de un reinicio y todavía no tiene lugar: en qué workspace apareció y si flota.
public struct ReturnedWindow: Equatable, Sendable {
    public let identity: WindowIdentity
    public let key: String
    public let floats: Bool

    public init(identity: WindowIdentity, key: String, floats: Bool = false) {
        self.identity = identity
        self.key = key
        self.floats = floats
    }
}

public struct SlotMatch: Equatable, Sendable {
    public let window: WindowID
    public let slot: WindowID
    /// El título confirma que es la misma ventana, entero o por una palabra.
    public let recognized: Bool

    public init(window: WindowID, slot: WindowID, recognized: Bool) {
        self.window = window
        self.slot = slot
        self.recognized = recognized
    }
}

/// El lugar guardado con el mismo título que una ventana que acaba de aparecer. Con dos iguales gana el de su workspace y después el
/// que se guardó primero. Con `anywhere` también vale el de otro workspace.
public func exactSlot(for window: ReturnedWindow, slots: [WindowID: Slot], anywhere: Bool) -> WindowID? {
    guard !window.identity.title.isEmpty else { return nil }
    return slots
        .filter { $0.value.identity == window.identity && (window.floats ? $0.value.key == nil : anywhere || $0.value.key == window.key || $0.value.key == nil) }
        .min { ($0.value.key == window.key ? 0 : 1, $0.key) < ($1.value.key == window.key ? 0 : 1, $1.key) }?.key
}

/// Reparte los lugares que quedan entre las ventanas que volvieron con otro título. En cada app, primero se emparejan las que
/// tienen el mismo título, después las que comparten una palabra que sólo tiene ese lugar («apps-espejo · crev» y «~/Code/crev»),
/// y con `guess`, después las que aparecieron en el workspace del lugar y, si queda una sola ventana y un solo lugar, esos dos.
/// `incomplete` son las apps con ventanas que todavía no se vieron: ahí no se puede decidir por descarte.
public func matchSlots(_ windows: [WindowID: ReturnedWindow], slots: [WindowID: Slot], anywhere: Bool, guess: Bool, incomplete: Set<String> = []) -> [SlotMatch] {
    var matches: [SlotMatch] = []
    for app in Set(windows.values.map(\.identity.bundleID)).sorted() {
        var pending = windows.filter { $0.value.identity.bundleID == app }
        var free = slots.filter { $0.value.identity.bundleID == app }
        let slotWords = free.mapValues { titleWords($0.identity.title) }

        func take(_ window: WindowID, _ slot: WindowID, recognized: Bool) {
            matches.append(SlotMatch(window: window, slot: slot, recognized: recognized))
            pending[window] = nil
            free[slot] = nil
        }
        func reachable(_ window: ReturnedWindow, _ slot: Slot) -> Bool {
            window.floats ? slot.key == nil : anywhere || slot.key == window.key || slot.key == nil
        }
        for (id, window) in pending.sorted(by: { $0.key < $1.key }) {
            if let slot = exactSlot(for: window, slots: free, anywhere: anywhere) { take(id, slot, recognized: true) }
        }
        // «Brave» o el nombre del perfil están en casi todos los títulos de la app: sólo sirve una palabra que no se repite.
        func unique(_ titles: [Set<String>]) -> Set<String> {
            var uses: [String: Int] = [:]
            for word in titles.joined() { uses[word, default: 0] += 1 }
            return Set(uses.filter { $0.value == 1 }.keys)
        }
        let telling = unique(Array(slotWords.values)).intersection(unique(pending.values.map { titleWords($0.identity.title) }))
        // De a un par por vez, el que más palabras comparte; si empatan, el que no cambia de workspace.
        while true {
            var best: (window: WindowID, slot: WindowID, words: Int, same: Int)?
            for (id, window) in pending.sorted(by: { $0.key < $1.key }) {
                let words = titleWords(window.identity.title).intersection(telling)
                for (slot, target) in free.sorted(by: { $0.key < $1.key }) where reachable(window, target) {
                    let shared = words.intersection(slotWords[slot] ?? []).count
                    let same = target.key == window.key ? 1 : 0
                    if shared > 0, (shared, same) > (best?.words ?? 0, best?.same ?? 0) { best = (id, slot, shared, same) }
                }
            }
            guard let best else { break }
            take(best.window, best.slot, recognized: true)
        }
        guard guess else { continue }
        for (id, window) in pending.sorted(by: { $0.key < $1.key }) where !window.floats {
            if let slot = free.filter({ $0.value.key == window.key }).keys.min() { take(id, slot, recognized: false) }
        }
        if anywhere, !incomplete.contains(app), pending.count == 1, free.count == 1,
           let (id, window) = pending.first, let (slot, target) = free.first, !window.floats, target.key != nil {
            take(id, slot, recognized: false)
        }
    }
    return matches
}

/// Las palabras de un título, sin las muy cortas ni los números, que se repiten en cualquiera.
func titleWords(_ title: String) -> Set<String> {
    Set(title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        .filter { $0.count >= 3 && $0.contains(where: \.isLetter) })
}

/// Qué escritorio es el Space del workspace "<monitor>#<Space>" en su monitor: 0 el primero de Mission Control. `desktops` lista
/// los escritorios de cada monitor en orden; "MAIN" vale para todos cuando los monitores comparten los Spaces.
public func desktopOrdinal(of key: String, desktops: [String: [Int]]) -> Int? {
    let parts = key.split(separator: "#")
    guard parts.count == 2, let space = Int(parts[1]),
          let list = desktops[parts[0].uppercased()] ?? desktops["MAIN"] else { return nil }
    return list.firstIndex(of: space)
}

/// Después de un reinicio macOS numera los Spaces de nuevo: el workspace pasa al escritorio que ocupa la misma posición en su monitor.
public func remappedKey(_ key: String, ordinal: Int, desktops: [String: [Int]]) -> String? {
    let parts = key.split(separator: "#")
    guard parts.count == 2, let list = desktops[parts[0].uppercased()] ?? desktops["MAIN"],
          list.indices.contains(ordinal) else { return nil }
    return "\(parts[0])#\(list[ordinal])"
}
