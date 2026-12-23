import Foundation

/// Quién originó lo que se anota: un atajo, el mouse, el menú, macOS (una app, un cambio de escritorio) o devTabs por su cuenta.
public enum ActivitySource: String, Codable, Sendable {
    case shortcut = "atajo", mouse, menu = "menú", system = "macOS", devTabs
}

/// Una línea de la bitácora de actividad. `changes` lleva sólo los workspaces que cambiaron, con su distribución antes y después
/// (ver `LayoutTree.summary`); `appeared` y `gone`, las ventanas que entraron o salieron.
public struct ActivityEvent: Codable, Equatable, Sendable {
    public struct Window: Codable, Equatable, Sendable {
        public var id: WindowID
        public var app: String
        public var title: String

        public init(id: WindowID, app: String, title: String) {
            self.id = id
            self.app = app
            self.title = title
        }
    }

    public struct Change: Codable, Equatable, Sendable {
        public var before: String
        public var after: String
    }

    public var time: Date
    public var action: String
    public var source: ActivitySource
    public var detail: [String: String]?
    public var window: Window?
    public var workspace: String?
    public var focused: WindowID?
    public var changes: [String: Change]?
    public var appeared: [Window]?
    public var gone: [Window]?

    public init(time: Date, action: String, source: ActivitySource, detail: [String: String] = [:]) {
        self.time = time
        self.action = action
        self.source = source
        self.detail = detail.isEmpty ? nil : detail
    }

    /// Una sola línea de JSON, con la hora en UTC y milisegundos.
    public func line() throws -> Data {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return try encoder.encode(self) + Data("\n".utf8)
    }
}

/// Lo que cambió entre dos distribuciones, por workspace. Uno que no estaba, o que ya no está, cuenta como vacío.
public func layoutChanges(from before: [String: String], to after: [String: String]) -> [String: ActivityEvent.Change] {
    var out: [String: ActivityEvent.Change] = [:]
    for name in Set(before.keys).union(after.keys) {
        let old = before[name] ?? "", new = after[name] ?? ""
        if old != new { out[name] = ActivityEvent.Change(before: old, after: new) }
    }
    return out
}

/// El archivo de cada día se llama "actividad-2026-12-22.jsonl".
public func activityFileName(day: String) -> String { "actividad-\(day).jsonl" }

/// De los archivos de una carpeta, los de actividad anteriores a `day`: son los que ya se pueden borrar.
public func expiredActivityFiles(_ names: [String], before day: String) -> [String] {
    names.filter { name in
        name.count == activityFileName(day: day).count && name.hasPrefix("actividad-") && name.hasSuffix(".jsonl")
            && name < activityFileName(day: day)
    }
}

extension LayoutTree {
    /// La distribución en una línea: `h0.5(1, tabs[2 *3])` es la 1 a la izquierda y un stack a la derecha con la 3 activa. `h` divide
    /// a lo ancho y `v` a lo alto, `acordeón` es el otro modo del stack, `~` marca una ventana oculta y `apagado`, el tiling apagado.
    public var summary: String {
        func describe(_ node: Node) -> String {
            if let split = node as? SplitNode {
                let ratio = (split.ratio * 100).rounded() / 100
                return "\(split.orientation == .horizontal ? "h" : "v")\(ratio)(\(describe(split.first)), \(describe(split.second)))"
            }
            guard let tile = node as? TileNode else { return "" }
            let list = tile.windows.map { window in
                (tile.isStack && window == tile.activeWindow ? "*" : "") + (hidden.contains(window) ? "~" : "") + "\(window)"
            }.joined(separator: " ")
            guard tile.isStack else { return list }
            return "\(tile.mode == .accordion ? "acordeón" : "tabs")\(tile.peek.map { ":\(Int($0))" } ?? "")[\(list)]"
        }
        let text = root.map(describe) ?? ""
        return enabled || text.isEmpty ? text : "apagado \(text)"
    }
}
