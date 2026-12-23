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

/// El lugar para una ventana que acaba de aparecer en el workspace `key`: uno de su app, en ese workspace o flotante. Gana el del
/// mismo título, después el del mismo workspace y, si empatan, el que se guardó primero (el número más bajo). Con `anywhere` también
/// vale el de otro workspace, sólo si el título es el mismo.
public func bestSlot(for identity: WindowIdentity, in key: String, slots: [WindowID: Slot], anywhere: Bool = false) -> WindowID? {
    func score(_ slot: Slot) -> Int { (slot.identity.title == identity.title ? 2 : 0) + (slot.key == key ? 1 : 0) }
    func reachable(_ slot: Slot) -> Bool {
        slot.key == key || slot.key == nil || (anywhere && !identity.title.isEmpty && slot.identity.title == identity.title)
    }
    return slots
        .filter { $0.value.identity.bundleID == identity.bundleID && reachable($0.value) }
        .max { (score($0.value), $1.key) < (score($1.value), $0.key) }?.key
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
